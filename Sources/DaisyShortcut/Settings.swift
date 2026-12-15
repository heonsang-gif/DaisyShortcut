import Foundation
import AppKit
import Carbon
import CoreGraphics
import ServiceManagement
import ApplicationServices
import IOKit.hid

enum InputSwitchKey: String, CaseIterable, Sendable {
    case rightCommand
    case rightOption
    case leftCommand
    case leftOption
    case leftControl
    case leftFn
    case capsLock
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case f13, f14, f15, f16, f17, f18, f19, f20

    static let primaryKeys: [InputSwitchKey] = [
        .rightCommand,
        .rightOption,
        .leftCommand,
        .leftOption,
        .leftControl,
        .leftFn,
        .capsLock
    ]

    static let standardFunctionKeys: [InputSwitchKey] = [
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12
    ]

    static let extendedFunctionKeys: [InputSwitchKey] = [
        .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20
    ]

    var isFunctionKey: Bool {
        switch self {
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12,
             .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return true
        default:
            return false
        }
    }

    var isCapsLock: Bool {
        self == .capsLock
    }

    var isSoloModifier: Bool {
        !isFunctionKey && !isCapsLock
    }

    var keyCode: Int {
        switch self {
        case .rightCommand: return kVK_RightCommand
        case .rightOption:  return kVK_RightOption
        case .leftCommand:  return kVK_Command
        case .leftOption:   return kVK_Option
        case .leftControl:  return kVK_Control
        case .leftFn:       return kVK_Function
        case .capsLock:     return kVK_CapsLock
        case .f1:  return kVK_F1
        case .f2:  return kVK_F2
        case .f3:  return kVK_F3
        case .f4:  return kVK_F4
        case .f5:  return kVK_F5
        case .f6:  return kVK_F6
        case .f7:  return kVK_F7
        case .f8:  return kVK_F8
        case .f9:  return kVK_F9
        case .f10: return kVK_F10
        case .f11: return kVK_F11
        case .f12: return kVK_F12
        case .f13: return kVK_F13
        case .f14: return kVK_F14
        case .f15: return kVK_F15
        case .f16: return kVK_F16
        case .f17: return kVK_F17
        case .f18: return kVK_F18
        case .f19: return kVK_F19
        case .f20: return kVK_F20
        }
    }

    var displayName: String {
        switch self {
        case .rightCommand: return "Right Command"
        case .rightOption:  return "Right Option"
        case .leftCommand:  return "Left Command"
        case .leftOption:   return "Left Option"
        case .leftControl:  return "Left Control"
        case .leftFn:       return "Left Fn"
        case .capsLock:     return "Caps Lock"
        default:            return rawValue.uppercased()
        }
    }

    var shortTitle: String {
        switch self {
        case .rightCommand: return "Right ⌘"
        case .rightOption:  return "Right ⌥"
        case .leftCommand:  return "Left ⌘"
        case .leftOption:   return "Left ⌥"
        case .leftControl:  return "Left ⌃"
        case .leftFn:       return "Left Fn"
        case .capsLock:     return "Caps Lock"
        default:            return rawValue.uppercased()
        }
    }

    var menuTitle: String {
        switch self {
        case .rightCommand: return "Right Command (Right ⌘)"
        case .rightOption:  return "Right Option (Right ⌥)"
        case .leftCommand:  return "Left Command (Left ⌘)"
        case .leftOption:   return "Left Option (Left ⌥)"
        case .leftControl:  return "Left Control (Left ⌃)"
        case .leftFn:       return "Left Fn (🌐)"
        case .capsLock:     return "Caps Lock (⇪)"
        default:            return rawValue.uppercased()
        }
    }
}

enum TopButtonAction: String, CaseIterable, Sendable {
    case gestures
    case back
    case forward
    case missionControl
    case appExpose
    case showDesktop
    case closeTab
    case refresh
    case copy
    case paste
    case switchLanguage

    var displayName: String {
        switch self {
        case .gestures:       return "Gestures"
        case .back:           return "Back"
        case .forward:        return "Forward"
        case .missionControl: return "Mission Control"
        case .appExpose:      return "App Exposé"
        case .showDesktop:    return "Show Desktop"
        case .closeTab:       return "Close Tab"
        case .refresh:        return "Refresh"
        case .copy:           return "Copy"
        case .paste:          return "Paste"
        case .switchLanguage: return "Switch Language"
        }
    }
}

enum SmartWheelAction: String, CaseIterable, Sendable {
    case back
    case forward
    case missionControl
    case appExpose
    case showDesktop
    case closeTab
    case refresh
    case copy
    case paste
    case switchLanguage
    case middleClick

    var displayName: String {
        switch self {
        case .back:           return "Back"
        case .forward:        return "Forward"
        case .missionControl: return "Mission Control"
        case .appExpose:      return "App Exposé"
        case .showDesktop:    return "Show Desktop"
        case .closeTab:       return "Close Tab"
        case .refresh:        return "Refresh"
        case .copy:           return "Copy"
        case .paste:          return "Paste"
        case .switchLanguage: return "Switch Language"
        case .middleClick:    return "Middle Click"
        }
    }
}

/// Thread-safe snapshot read on the high-priority CGEventTap / HID threads with zero MainActor overhead.
struct SettingsSnapshot: Sendable {
    var isInputSwitchEnabled: Bool
    var inputSwitchKey: InputSwitchKey
    var isWindowsCopyPasteEnabled: Bool
    var isRedDotQuitEnabled: Bool
    var isGreenDotMaximizeEnabled: Bool
    var isMouseGestureEnabled: Bool
    var topButtonAction: TopButtonAction
    var isSmartWheelActionEnabled: Bool
    var smartWheelAction: SmartWheelAction
    var isMouseSideButtonsEnabled: Bool
    var naturalMouseScrolling: Bool
    var systemNaturalScrolling: Bool
    var gestureThreshold: Double
    var excludedBundleIDs: Set<String>
    var terminalBundleIDs: Set<String>
}

final class RuntimeConfig: @unchecked Sendable {
    static let shared = RuntimeConfig()
    private let lock = NSLock()
    private var _snapshot: SettingsSnapshot

    static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.heonsang.DaisyShortcut"
    ]

    static let defaultTerminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "co.zeit.hyper"
    ]

    private init() {
        let d = UserDefaults.standard
        let sysNatural = Self.readSystemNaturalScrolling()
        d.register(defaults: [
            "inputSwitchEnabled": true,
            "inputSwitchKey": InputSwitchKey.rightCommand.rawValue,
            "windowsCopyPasteEnabled": true,
            "redDotQuitEnabled": true,
            "greenDotMaximizeEnabled": true,
            "mouseGestureEnabled": true,
            "topButtonAction": TopButtonAction.gestures.rawValue,
            "smartWheelActionEnabled": true,
            "smartWheelAction": SmartWheelAction.back.rawValue,
            "mouseSideButtonsEnabled": true,
            "naturalMouseScrolling": sysNatural,
            "gestureThreshold": 40.0
        ])
        let savedKey = d.string(forKey: "inputSwitchKey").flatMap(InputSwitchKey.init(rawValue:)) ?? .rightCommand
        let savedTopButton = d.string(forKey: "topButtonAction").flatMap(TopButtonAction.init(rawValue:)) ?? .gestures
        let savedSmartWheel = d.string(forKey: "smartWheelAction").flatMap(SmartWheelAction.init(rawValue:)) ?? .back
        _snapshot = SettingsSnapshot(
            isInputSwitchEnabled: d.bool(forKey: "inputSwitchEnabled"),
            inputSwitchKey: savedKey,
            isWindowsCopyPasteEnabled: d.bool(forKey: "windowsCopyPasteEnabled"),
            isRedDotQuitEnabled: d.bool(forKey: "redDotQuitEnabled"),
            isGreenDotMaximizeEnabled: d.bool(forKey: "greenDotMaximizeEnabled"),
            isMouseGestureEnabled: d.bool(forKey: "mouseGestureEnabled"),
            topButtonAction: savedTopButton,
            isSmartWheelActionEnabled: d.bool(forKey: "smartWheelActionEnabled"),
            smartWheelAction: savedSmartWheel,
            isMouseSideButtonsEnabled: d.bool(forKey: "mouseSideButtonsEnabled"),
            naturalMouseScrolling: d.bool(forKey: "naturalMouseScrolling"),
            systemNaturalScrolling: sysNatural,
            gestureThreshold: d.double(forKey: "gestureThreshold"),
            excludedBundleIDs: Self.defaultExcludedBundleIDs,
            terminalBundleIDs: Self.defaultTerminalBundleIDs
        )
    }

    static func readSystemNaturalScrolling() -> Bool {
        if let val = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.swipescrolldirection"] as? Bool {
            return val
        }
        return true
    }

    func refreshSystemNaturalScrolling() {
        let sysNatural = Self.readSystemNaturalScrolling()
        update { $0.systemNaturalScrolling = sysNatural }
    }

    var snapshot: SettingsSnapshot {
        lock.withLock { _snapshot }
    }

    func update(_ mutate: (inout SettingsSnapshot) -> Void) {
        lock.withLock { mutate(&_snapshot) }
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var isInputSwitchEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isInputSwitchEnabled, forKey: "inputSwitchEnabled")
            RuntimeConfig.shared.update { $0.isInputSwitchEnabled = isInputSwitchEnabled }
        }
    }

    @Published var inputSwitchKey: InputSwitchKey {
        didSet {
            UserDefaults.standard.set(inputSwitchKey.rawValue, forKey: "inputSwitchKey")
            RuntimeConfig.shared.update { $0.inputSwitchKey = inputSwitchKey }
        }
    }

    @Published var isWindowsCopyPasteEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isWindowsCopyPasteEnabled, forKey: "windowsCopyPasteEnabled")
            RuntimeConfig.shared.update { $0.isWindowsCopyPasteEnabled = isWindowsCopyPasteEnabled }
        }
    }

    @Published var isRedDotQuitEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isRedDotQuitEnabled, forKey: "redDotQuitEnabled")
            RuntimeConfig.shared.update { $0.isRedDotQuitEnabled = isRedDotQuitEnabled }
        }
    }

    @Published var isGreenDotMaximizeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isGreenDotMaximizeEnabled, forKey: "greenDotMaximizeEnabled")
            RuntimeConfig.shared.update { $0.isGreenDotMaximizeEnabled = isGreenDotMaximizeEnabled }
        }
    }

    @Published var isMouseGestureEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMouseGestureEnabled, forKey: "mouseGestureEnabled")
            RuntimeConfig.shared.update { $0.isMouseGestureEnabled = isMouseGestureEnabled }
        }
    }

    @Published var topButtonAction: TopButtonAction {
        didSet {
            UserDefaults.standard.set(topButtonAction.rawValue, forKey: "topButtonAction")
            RuntimeConfig.shared.update { $0.topButtonAction = topButtonAction }
        }
    }

    @Published var isSmartWheelActionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isSmartWheelActionEnabled, forKey: "smartWheelActionEnabled")
            RuntimeConfig.shared.update { $0.isSmartWheelActionEnabled = isSmartWheelActionEnabled }
        }
    }

    @Published var smartWheelAction: SmartWheelAction {
        didSet {
            UserDefaults.standard.set(smartWheelAction.rawValue, forKey: "smartWheelAction")
            RuntimeConfig.shared.update { $0.smartWheelAction = smartWheelAction }
        }
    }

    @Published var isMouseSideButtonsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMouseSideButtonsEnabled, forKey: "mouseSideButtonsEnabled")
            RuntimeConfig.shared.update { $0.isMouseSideButtonsEnabled = isMouseSideButtonsEnabled }
        }
    }

    @Published var naturalMouseScrolling: Bool {
        didSet {
            UserDefaults.standard.set(naturalMouseScrolling, forKey: "naturalMouseScrolling")
            RuntimeConfig.shared.update { $0.naturalMouseScrolling = naturalMouseScrolling }
        }
    }

    private var isSyncingLaunchAtLogin = false
    @Published var launchAtLogin: Bool = false {
        didSet {
            guard !isSyncingLaunchAtLogin, launchAtLogin != oldValue else { return }
            setLaunchAtLogin(launchAtLogin)
        }
    }
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasInputMonitoringPermission: Bool = false
    @Published var connectedMouseName: String? = nil
    @Published var permissionRefreshNote: String? = nil

    private static let launchAgentLabel = "com.heonsang.DaisyShortcut"

    private static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist")
    }

    private static var installedAppPath: String {
        let standardPath = "/Applications/Daisy Shortcut.app"
        if FileManager.default.fileExists(atPath: standardPath) {
            return standardPath
        }
        return Bundle.main.bundlePath
    }

    private init() {
        let snap = RuntimeConfig.shared.snapshot
        self.isInputSwitchEnabled = snap.isInputSwitchEnabled
        self.inputSwitchKey = snap.inputSwitchKey
        self.isWindowsCopyPasteEnabled = snap.isWindowsCopyPasteEnabled
        self.isRedDotQuitEnabled = snap.isRedDotQuitEnabled
        self.isGreenDotMaximizeEnabled = snap.isGreenDotMaximizeEnabled
        self.isMouseGestureEnabled = snap.isMouseGestureEnabled
        self.topButtonAction = snap.topButtonAction
        self.isSmartWheelActionEnabled = snap.isSmartWheelActionEnabled
        self.smartWheelAction = snap.smartWheelAction
        self.isMouseSideButtonsEnabled = snap.isMouseSideButtonsEnabled
        self.naturalMouseScrolling = snap.naturalMouseScrolling

        // Migrate any previous SMAppService registration (unreliable for ad-hoc signed apps) to a user LaunchAgent.
        let smStatus = SMAppService.mainApp.status
        if smStatus == .enabled || smStatus == .requiresApproval {
            try? SMAppService.mainApp.unregister()
            Self.installLaunchAgent()
        }
        isSyncingLaunchAtLogin = true
        self.launchAtLogin = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)
        isSyncingLaunchAtLogin = false
        refreshPermissions()
    }

    func refreshPermissions(showFeedback: Bool = false) {
        let ax = AXIsProcessTrusted()
        let hidGranted = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
        let cgGranted = CGPreflightListenEventAccess()
        let im = hidGranted || cgGranted

        if hasAccessibilityPermission != ax {
            hasAccessibilityPermission = ax
        }
        if hasInputMonitoringPermission != im {
            hasInputMonitoringPermission = im
        }

        if hasAccessibilityPermission && hasInputMonitoringPermission {
            if permissionRefreshNote != nil {
                permissionRefreshNote = nil
            }
        } else if showFeedback {
            permissionRefreshNote = "Still missing. If already enabled in System Settings, click Relaunch (or remove & re-add Daisy Shortcut)."
        }
    }

    func requestAccessibilityPermission() {
        // Trigger macOS system prompt so Daisy Shortcut is registered in the Accessibility privacy list.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openPrivacyPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        refreshPermissions()
    }

    func requestInputMonitoringPermission() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        _ = CGRequestListenEventAccess()
        openPrivacyPane("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        refreshPermissions()
    }

    func relaunchApp() {
        let appPath = Self.installedAppPath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.35 && /usr/bin/open \"$1\"", "--", appPath]
        try? process.run()
        NSApp.terminate(nil)
    }

    private func openPrivacyPane(_ urlString: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [urlString]
        if (try? process.run()) == nil, let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        // Always clear SMAppService so there is never a stale or duplicate login registration.
        try? SMAppService.mainApp.unregister()

        if enabled {
            Self.installLaunchAgent()
        } else {
            try? FileManager.default.removeItem(at: Self.launchAgentURL)
        }
        isSyncingLaunchAtLogin = true
        launchAtLogin = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)
        isSyncingLaunchAtLogin = false
    }

    private static func installLaunchAgent() {
        let dir = launchAgentURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": ["/usr/bin/open", installedAppPath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]

        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: launchAgentURL, options: .atomic)
        }
    }
}
