// Media keys and the haptic tick. Both go through AppKit.

import AppKit
import ApplicationServices

/// `MediaKeySending`: posts the same system-defined events the keyboard's media keys produce.
final class LiveMediaKeys: MediaKeySending {
    /// NX_KEYTYPE_PLAY, NX_KEYTYPE_NEXT and NX_KEYTYPE_PREVIOUS from IOKit's ev_keymap.h.
    private static func keyCode(_ key: MediaKey) -> Int {
        switch key {
        case .playPause: return 16
        case .nextTrack: return 17
        case .previousTrack: return 18
        }
    }

    /// One half of a key press: NX_SYSDEFINED, subtype 8 (NX_SUBTYPE_AUX_CONTROL_BUTTONS),
    /// with the key in the high word of data1 and 0xA (down) or 0xB (up) in the next byte.
    private static func event(keyCode: Int, down: Bool) -> CGEvent? {
        let state = down ? 0xA : 0xB
        return NSEvent.otherEvent(
            with: .systemDefined, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
            timestamp: 0, windowNumber: 0, context: nil,
            subtype: 8, data1: (keyCode << 16) | (state << 8), data2: -1)?.cgEvent
    }

    @discardableResult func send(_ key: MediaKey) -> Bool {
        // Without the Accessibility permission the system drops posted events without saying so.
        guard AXIsProcessTrusted() else { return false }
        let code = LiveMediaKeys.keyCode(key)
        // Both halves are made before either is posted, so a key can never be left down.
        guard let down = LiveMediaKeys.event(keyCode: code, down: true),
              let up = LiveMediaKeys.event(keyCode: code, down: false)
        else { return false }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

/// `HapticTicking` on the Force Touch trackpad.
final class LiveHaptics: HapticTicking {
    func tick() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { LiveHaptics.perform() }
            return
        }
        LiveHaptics.perform()
    }

    private static func perform() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}
