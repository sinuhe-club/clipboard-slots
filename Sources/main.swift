import AppKit
import ApplicationServices

private func keyboardCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                              _ context: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let app = Unmanaged<ClipboardApp>.fromOpaque(context).takeUnretainedValue()
    return app.handleKey(proxy, type, event) ? nil : Unmanaged.passUnretained(event)
}

final class ClipboardApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let shortcuts = Shortcuts()
    private let clipboard = ClipboardSlots()
    private let availability = ShortcutAvailability()
    private let menu = NSMenu()
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var statusItem: NSStatusItem?
    private var overviewWindow: SlotOverviewWindow?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var permissionTimer: Timer?
    private var message = "Shortcuts ready"

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "Clipboard Slots")
        statusItem?.button?.toolTip = "Clipboard Slots"
        statusItem?.menu = menu
        menu.delegate = self
        clipboard.onStatus = { [weak self] message in self?.message = message }
        clipboard.onShowOverview = { [weak self] in self?.showOverview() }
        refreshTap()
        showOverview()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshTap()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showOverview()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        stopTap()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshTap()
        menu.removeAllItems()
        status.title = availability.state == .ready ? message : availability.state.title
        menu.addItem(status)
        if let title = availability.state.actionTitle {
            add(title, action: #selector(openShortcutSetup))
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy   ⌘ + number + C", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "Paste  ⌘ + number + V", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        add("Show Clipboard Slots…", action: #selector(requestOverview))
        for slot in 1...Shortcuts.slotCount {
            menu.addItem(withTitle: "Slot \(slot)   \(clipboard.contents(in: slot) == nil ? "Empty" : "Saved")",
                         action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        add("Quit Clipboard Slots", action: #selector(NSApplication.terminate(_:)), target: NSApp)
    }

    func handleKey(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            shortcuts.reset()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        return shortcuts.handle(type, event: event, replay: { $0.tapPostEvent(proxy) },
                                trigger: clipboard.enqueue)
    }

    @objc private func requestOverview() {
        clipboard.enqueue(.showOverview)
    }

    private func showOverview() {
        if overviewWindow == nil {
            overviewWindow = SlotOverviewWindow(
                clipboard: clipboard,
                availability: availability,
                openShortcutSetup: { [weak self] in self?.openShortcutSetup() }
            )
        }
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        overviewWindow?.makeKeyAndOrderFront(nil)
    }

    private func refreshTap() {
        guard otherCopies().isEmpty else {
            stopTap()
            updateAvailability(.duplicate)
            return
        }
        guard AXIsProcessTrusted() else {
            stopTap()
            updateAvailability(.accessibility)
            return
        }
        if let tap {
            if CGEvent.tapIsEnabled(tap: tap) {
                updateAvailability(.ready)
                return
            }
            stopTap()
        }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let newTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                             options: .defaultTap, eventsOfInterest: mask, callback: keyboardCallback,
                                             userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0) else {
            updateAvailability(CGPreflightListenEventAccess() ? .unavailable : .inputMonitoring)
            return
        }
        tap = newTap
        tapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        updateAvailability(CGEvent.tapIsEnabled(tap: newTap) ? .ready : .unavailable)
    }

    private func updateAvailability(_ state: ShortcutAvailability.State) {
        if availability.state != state { availability.state = state }
    }

    private func otherCopies() -> [NSRunningApplication] {
        guard let identifier = Bundle.main.bundleIdentifier else { return [] }
        let current = NSRunningApplication.current.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { $0.processIdentifier != current && !$0.isTerminated }
    }

    private func stopTap() {
        if let tap { CFMachPortInvalidate(tap) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        shortcuts.reset()
    }

    private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    private func add(_ title: String, action: Selector, target: AnyObject? = nil) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = target ?? self
    }

    @objc private func openShortcutSetup() {
        refreshTap()
        switch availability.state {
        case .duplicate:
            confirmQuitOtherCopies()
        case .accessibility:
            requestAccessibility()
            openPrivacyPane("Privacy_Accessibility")
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
            openPrivacyPane("Privacy_ListenEvent")
        case .ready, .unavailable:
            break
        }
    }

    private func confirmQuitOtherCopies() {
        showOverview()
        guard let overviewWindow, overviewWindow.attachedSheet == nil else { return }
        let copies = otherCopies()
        guard !copies.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Quit the other copies of Clipboard Slots?"
        alert.informativeText = "Quitting those copies clears any clips saved in them."
        alert.addButton(withTitle: "Quit Other Copies")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: overviewWindow) { response in
            guard response == .alertFirstButtonReturn else { return }
            for copy in copies { _ = copy.terminate() }
        }
    }

    private func openPrivacyPane(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

let application = NSApplication.shared
let delegate = ClipboardApp()
application.setActivationPolicy(.accessory)
application.delegate = delegate
application.run()
