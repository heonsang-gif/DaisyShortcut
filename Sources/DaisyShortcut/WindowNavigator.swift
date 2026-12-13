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
            postKeyCombo(keyCode: CGKeyCode(kVK_UpArrow), flags: .maskControl, includeSecondaryFn: true)
        }
    }

    static func triggerAppExpose() {
        if let fn = sendCoreDockNotification {
            fn("com.apple.expose.front.awake" as CFString, nil)
        } else {
            postKeyCombo(keyCode: CGKeyCode(kVK_DownArrow), flags: .maskControl, includeSecondaryFn: true)
        }
    }

    static func triggerShowDesktop() {
        if let fn = sendCoreDockNotification {
            fn("com.apple.showdesktop.awake" as CFString, nil)
        } else {
            postKeyCombo(keyCode: CGKeyCode(kVK_F11), flags: [], includeSecondaryFn: true)
        }
    }

    static func switchDesktopLeft() {
        postKeyCombo(keyCode: CGKeyCode(kVK_LeftArrow), flags: .maskControl, includeSecondaryFn: true)
    }

    static func switchDesktopRight() {
        postKeyCombo(keyCode: CGKeyCode(kVK_RightArrow), flags: .maskControl, includeSecondaryFn: true)
    }

    static func navigateBack() {
        postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_LeftBracket), flags: .maskCommand)
    }

    static func navigateForward() {
        postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_RightBracket), flags: .maskCommand)
    }

    @MainActor
    static func performTopButtonAction(_ action: TopButtonAction) {
        switch action {
        case .gestures:
            break
        case .back:
            navigateBack()
        case .forward:
            navigateForward()
        case .missionControl:
            triggerMissionControl()
        case .appExpose:
            triggerAppExpose()
        case .showDesktop:
            triggerShowDesktop()
        case .closeTab:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_W), flags: .maskCommand)
        case .refresh:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_R), flags: .maskCommand)
        case .copy:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
        case .paste:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        case .switchLanguage:
            InputSwitcher.shared.switchToNextInputSourceNow()
        }
    }

    @MainActor
    static func performSmartWheelAction(_ action: SmartWheelAction) {
        switch action {
        case .back:
            navigateBack()
        case .forward:
            navigateForward()
        case .missionControl:
            triggerMissionControl()
        case .appExpose:
            triggerAppExpose()
        case .showDesktop:
            triggerShowDesktop()
        case .closeTab:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_W), flags: .maskCommand)
        case .refresh:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_R), flags: .maskCommand)
        case .copy:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
        case .paste:
            postKeyCombo(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        case .switchLanguage:
            InputSwitcher.shared.switchToNextInputSourceNow()
        case .middleClick:
            break
        }
    }

    private static func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags, includeSecondaryFn: Bool = false) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        let combinedFlags = includeSecondaryFn
            ? CGEventFlags(rawValue: flags.rawValue | CGEventFlags.maskSecondaryFn.rawValue)
            : flags
        down.flags = combinedFlags
        up.flags = combinedFlags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
