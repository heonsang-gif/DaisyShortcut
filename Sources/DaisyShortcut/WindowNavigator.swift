import Foundation
import CoreGraphics
import Carbon
import AppKit

/// Zero-delay window navigation actions (Mission Control, App Exposé, Switch Desktops).
enum WindowNavigator {
    private typealias CoreDockSendNotificationFunc = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Void

    private static let sendCoreDockNotification: CoreDockSendNotificationFunc? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(handle, "CoreDockSendNotification") else {
            return nil
        }
        return unsafeBitCast(sym, to: CoreDockSendNotificationFunc.self)
    }()

    static func triggerMissionControl() {
        if let fn = sendCoreDockNotification {
            fn("com.apple.expose.awake" as CFString, nil)
        } else {
            postKeyCombo(keyCode: CGKeyCode(kVK_UpArrow), flags: .maskControl)
        }
    }

    static func triggerAppExpose() {
        if let fn = sendCoreDockNotification {
            fn("com.apple.expose.front.awake" as CFString, nil)
        } else {
            postKeyCombo(keyCode: CGKeyCode(kVK_DownArrow), flags: .maskControl)
        }
    }

    static func switchDesktopLeft() {
        postKeyCombo(keyCode: CGKeyCode(kVK_LeftArrow), flags: .maskControl)
    }

    static func switchDesktopRight() {
        postKeyCombo(keyCode: CGKeyCode(kVK_RightArrow), flags: .maskControl)
    }

    private static func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        // Include secondaryFn flag for arrow keys to match native macOS Mission Control / Space shortcuts
        let combinedFlags = CGEventFlags(rawValue: flags.rawValue | CGEventFlags.maskSecondaryFn.rawValue)
        down.flags = combinedFlags
        up.flags = combinedFlags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
