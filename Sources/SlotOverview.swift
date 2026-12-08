import AppKit
import SwiftUI

final class SlotOverviewWindow: NSWindow {
    init(clipboard: ClipboardSlots, availability: ShortcutAvailability, openShortcutSetup: @escaping () -> Void) {
        super.init(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let controller = NSHostingController(rootView: SlotOverview(
            clipboard: clipboard,
            availability: availability,
            openShortcutSetup: openShortcutSetup,
            close: { [weak self] in self?.close() }
        ))
        controller.sizingOptions = []
        contentViewController = controller
        title = "Clipboard Slots"
        isReleasedWhenClosed = false
        // Installing the hosting controller can replace the initial content size.
        contentMinSize = NSSize(width: 500, height: 240)
        setContentSize(NSSize(width: 540, height: 440))
        center()
    }
}

final class ShortcutAvailability: ObservableObject {
    enum State {
        case ready, duplicate, accessibility, inputMonitoring, unavailable

        var title: String {
            switch self {
            case .ready: return "Shortcuts ready"
            case .duplicate: return "Another copy of Clipboard Slots is running"
            case .accessibility: return "Accessibility permission needed"
            case .inputMonitoring: return "Input Monitoring permission needed"
            case .unavailable: return "Keyboard shortcuts unavailable. Try quitting and reopening the app."
            }
        }

        var actionTitle: String? {
            switch self {
            case .duplicate: return "Quit Other Copies…"
            case .accessibility: return "Open Accessibility Settings…"
            case .inputMonitoring: return "Open Input Monitoring Settings…"
            case .ready, .unavailable: return nil
            }
        }
    }

    @Published var state: State = .unavailable
}

struct SlotOverview: View {
    @ObservedObject var clipboard: ClipboardSlots
    @ObservedObject var availability: ShortcutAvailability
    let openShortcutSetup: () -> Void
    let close: () -> Void

    private var filledSlots: [Int] {
        (1...Shortcuts.slotCount).filter { clipboard.contents(in: $0) != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(availability.state.title,
                      systemImage: availability.state == .ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .imageScale(.medium)
                    .foregroundStyle(availability.state == .ready ? Color.secondary : Color.primary)
                Spacer()
                if let title = availability.state.actionTitle {
                    Button(title, action: openShortcutSetup)
                }
            }
            .padding(14)
            Divider()
            clips
        }
        .onExitCommand(perform: close)
    }

    private var clips: some View {
        Group {
            if filledSlots.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clipboard")
                        .font(.system(size: 30))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("No saved clips").font(.headline)
                    if availability.state == .ready {
                        Text("Select something in another app, then hold ⌘ and a number from 1–9 and tap C.")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(filledSlots, id: \.self) { slot in
                            if let content = clipboard.contents(in: slot) {
                                SlotCard(slot: slot, previews: content.previews, clipboard: clipboard)
                                    .id(content.id)
                            }
                        }
                    }
                    .padding(18)
                }
            }
        }
    }

}

private struct SlotCard: View {
    let slot: Int
    let previews: [ClipboardContents.Preview]
    let clipboard: ClipboardSlots
    @State private var copying = false
    @State private var result: Bool?

    private var icon: String {
        switch result {
        case .some(true): return "checkmark"
        case .some(false): return "exclamationmark.circle"
        case .none: return "document.on.document"
        }
    }

    private var feedback: String {
        switch result {
        case .some(true): return "Copied to clipboard"
        case .some(false): return "Could not copy"
        case .none: return "Copy slot \(slot) to clipboard"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Slot \(slot)")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .allowsHitTesting(false)
                Spacer()
                Text("⌘ + \(slot) + V")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                Button(action: copy) {
                    Image(systemName: icon)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(copying)
                .help(feedback)
                .accessibilityLabel("Copy slot \(slot) to clipboard")
                .accessibilityValue(result == nil ? "" : feedback)
            }
            ForEach(previews.indices, id: \.self) { index in
                if index > 0 { Divider().allowsHitTesting(false) }
                SlotPreview(preview: previews[index])
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // The background receives clicks that aren't handled by the copy icon or video controls.
            Button(action: copy) {
                let shape = RoundedRectangle(cornerRadius: 10)
                shape.fill(.quaternary).contentShape(shape)
            }
            .buttonStyle(.plain)
            .disabled(copying)
            .accessibilityHidden(true)
        }
        .task(id: result) {
            guard result != nil else { return }
            do {
                try await Task.sleep(for: .seconds(2))
                result = nil
            } catch {}
        }
    }

    private func copy() {
        guard !copying else { return }
        copying = true
        result = nil
        clipboard.copyToClipboard(slot: slot) { copied in
            copying = false
            result = copied
        }
    }
}

private struct SlotPreview: View {
    let preview: ClipboardContents.Preview

    var body: some View {
        switch preview {
        case let .text(text):
            Text(verbatim: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
        case let .image(source):
            ImageClipPreview(source: source).allowsHitTesting(false)
        case let .video(url):
            VideoClipPreview(url: url)
        case let .other(type):
            Label(type, systemImage: "doc")
                .foregroundStyle(.secondary)
                .allowsHitTesting(false)
        }
    }
}
