import Carbon
import CoreGraphics

final class Shortcuts {
    enum Action {
        case copy, paste

        var keyCode: CGKeyCode {
            switch self {
            case .copy: return CGKeyCode(kVK_ANSI_C)
            case .paste: return CGKeyCode(kVK_ANSI_V)
            }
        }
    }

    enum Command {
        case slot(Action, Int)
        case showOverview
    }

    static let generatedEventTag: Int64 = 0x43534C4F54
    private static let numberKeys = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                    kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
    static let slotCount = numberKeys.count - 1

    private struct NumberKey {
        let code: CGKeyCode
        let slot: Int
        var deferredKeyDown: CGEvent?
    }

    private var number: NumberKey?
    private var suppressedKeys: Set<CGKeyCode> = []

    func reset() {
        number = nil
        suppressedKeys.removeAll()
    }

    // Returns true for events that should be kept from the frontmost app.
    func handle(_ type: CGEventType, event: CGEvent, replay: (CGEvent) -> Void,
                trigger: (Command) -> Void) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == Self.generatedEventTag {
            return false
        }

        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        let commandOnly = event.flags.intersection(modifiers) == .maskCommand
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        switch type {
        case .flagsChanged:
            if !commandOnly { releaseNumber(replay: replay) }
            return false
        case .keyUp:
            if number?.code == code { releaseNumber(replay: replay) }
            return suppressedKeys.remove(code) != nil
        case .keyDown:
            break
        default:
            return false
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if suppressedKeys.contains(code) || (isRepeat && number?.code == code) {
            return true
        }

        if commandOnly, !isRepeat, let active = number, let command = command(for: code, slot: active.slot) {
            number?.deferredKeyDown = nil
            suppressedKeys.insert(active.code)
            suppressedKeys.insert(code)
            trigger(command)
            return true
        }

        releaseNumber(replay: replay)
        if commandOnly, !isRepeat, let index = Self.numberKeys.firstIndex(of: Int(code)),
           let deferred = event.copy() {
            number = NumberKey(code: code, slot: index, deferredKeyDown: deferred)
            return true
        }
        return false
    }

    private func command(for code: CGKeyCode, slot: Int) -> Command? {
        if code == Action.paste.keyCode {
            return slot == 0 ? .showOverview : .slot(.paste, slot)
        }
        if code == Action.copy.keyCode, slot > 0 { return .slot(.copy, slot) }
        return nil
    }

    private func releaseNumber(replay: (CGEvent) -> Void) {
        if let event = number?.deferredKeyDown { replay(event) }
        number = nil
    }
}
