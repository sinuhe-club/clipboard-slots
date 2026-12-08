import AppKit
import UniformTypeIdentifiers

struct ClipboardContents {
    let id = UUID()

    enum ImageSource: Equatable, Sendable {
        case data(Data)
        case file(URL)
    }

    enum Preview {
        case text(String)
        case image(ImageSource)
        case video(URL)
        case other(String)
    }

    private typealias Representation = (type: NSPasteboard.PasteboardType, data: Data)
    private let items: [[Representation]]

    init?(_ pasteboard: NSPasteboard) {
        guard let items = pasteboard.pasteboardItems else { return nil }
        self.items = items.compactMap { item in
            let representations = item.types.compactMap { type -> Representation? in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return representations.isEmpty ? nil : representations
        }
        guard !self.items.isEmpty else { return nil }
    }

    var previews: [Preview] {
        items.map { representations in
            if let file = representations.first(where: { $0.type == .fileURL }),
               let url = URL(dataRepresentation: file.data, relativeTo: nil), url.isFileURL {
                return Self.filePreview(for: url) ?? .text(url.path)
            }
            if let image = representations.first(where: { UTType($0.type.rawValue)?.conforms(to: .image) == true }) {
                return .image(.data(image.data))
            }
            let link = representations.first(where: { $0.type == .URL })
                .flatMap { URL(dataRepresentation: $0.data, relativeTo: nil) }
            if let link, let preview = Self.filePreview(for: link) { return preview }
            for representation in representations {
                switch representation.type.rawValue {
                case NSPasteboard.PasteboardType.string.rawValue:
                    if let text = String(data: representation.data, encoding: .utf8) { return Self.textPreview(text) }
                case "public.utf16-plain-text", "public.utf16-external-plain-text":
                    if let text = String(data: representation.data, encoding: .utf16) { return Self.textPreview(text) }
                default:
                    break
                }
            }
            if let link { return .text(link.absoluteString) }
            if let rtf = representations.first(where: { $0.type == .rtf }),
               let text = NSAttributedString(rtf: rtf.data, documentAttributes: nil)?.string {
                return .text(text)
            }
            let type = representations[0].type.rawValue
            return .other(UTType(type)?.localizedDescription ?? type)
        }
    }

    private static func textPreview(_ text: String) -> Preview {
        guard text.rangeOfCharacter(from: .newlines) == nil else { return .text(text) }
        let fileURL = text.hasPrefix("/") ? URL(fileURLWithPath: text) : URL(string: text)
        return fileURL.flatMap(filePreview) ?? .text(text)
    }

    private static func filePreview(for url: URL) -> Preview? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .image) { return .image(.file(url)) }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video(url) }
        return nil
    }

    func write(to pasteboard: NSPasteboard) -> Bool {
        let objects = items.map { representations in
            let item = NSPasteboardItem()
            for (type, data) in representations {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects(objects)
    }
}

final class ClipboardSlots: ObservableObject {
    private enum Request {
        case slot(Shortcuts.Action, Int, pid_t)
        case showOverview
        case copyToClipboard(Int, (Bool) -> Void)
    }

    private let pasteboard: NSPasteboard
    @Published private var slots: [Int: ClipboardContents] = [:]
    private var queue: [Request] = []
    private var busy = false
    var onStatus: ((String) -> Void)?
    var onShowOverview: (() -> Void)?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func contents(in slot: Int) -> ClipboardContents? { slots[slot] }

    func copyToClipboard(slot: Int, completion: @escaping (Bool) -> Void) {
        queue.append(.copyToClipboard(slot, completion))
        runNext()
    }

    func enqueue(_ command: Shortcuts.Command) {
        switch command {
        case let .slot(action, slot):
            guard let target = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            queue.append(.slot(action, slot, target))
        case .showOverview:
            queue.append(.showOverview)
        }
        // Return control to the event tap before asking the source app to copy or paste.
        DispatchQueue.main.async { self.runNext() }
    }

    private func runNext() {
        while !busy, !queue.isEmpty {
            let request = queue.removeFirst()
            let action: Shortcuts.Action
            let slot: Int
            let target: pid_t
            switch request {
            case .showOverview:
                onShowOverview?()
                continue
            case let .copyToClipboard(slot, completion):
                let copied = writeSlotToClipboard(slot)
                onStatus?(copied ? "Copied slot \(slot) to the clipboard" : "Could not copy slot \(slot)")
                completion(copied)
                continue
            case let .slot(slotAction, slotNumber, targetProcess):
                (action, slot, target) = (slotAction, slotNumber, targetProcess)
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else {
                onStatus?("Shortcut skipped after switching apps")
                continue
            }
            guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: action.keyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: action.keyCode, keyDown: false) else {
                onStatus?("Could not send the shortcut")
                continue
            }
            let initialChange = pasteboard.changeCount
            if action == .paste {
                guard slots[slot] != nil else {
                    onStatus?("Slot \(slot) is empty")
                    NSSound.beep()
                    continue
                }
                guard writeSlotToClipboard(slot) else {
                    onStatus?("Could not load slot \(slot)")
                    continue
                }
            }
            busy = true
            for event in [keyDown, keyUp] {
                event.flags = .maskCommand
                event.setIntegerValueField(.eventSourceUserData, value: Shortcuts.generatedEventTag)
                event.post(tap: .cgSessionEventTap)
            }
            switch action {
            case .copy:
                pollCopy(slot: slot, initialChange: initialChange, deadline: .now() + .milliseconds(750))
            case .paste:
                onStatus?("Loaded slot \(slot) for paste")
                // Give the receiving app time to read the clipboard before running a queued shortcut.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { self.finish() }
            }
        }
    }

    private func writeSlotToClipboard(_ slot: Int) -> Bool {
        slots[slot]?.write(to: pasteboard) ?? false
    }

    private func pollCopy(slot: Int, initialChange: Int, deadline: DispatchTime) {
        let change = pasteboard.changeCount
        if change != initialChange, let contents = ClipboardContents(pasteboard), pasteboard.changeCount == change {
            slots[slot] = contents
            onStatus?("Copied to slot \(slot)")
            finish()
        } else if .now() >= deadline {
            onStatus?("No new clipboard content for slot \(slot)")
            finish()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) {
                self.pollCopy(slot: slot, initialChange: initialChange, deadline: deadline)
            }
        }
    }

    private func finish() {
        busy = false
        runNext()
    }
}
