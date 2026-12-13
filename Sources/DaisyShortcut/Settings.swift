import Foundation
import AppKit
import CoreGraphics
import ServiceManagement
import ApplicationServices
import IOKit.hid

/// Thread-safe snapshot read on the high-priority CGEventTap / HID threads with zero MainActor overhead.
struct SettingsSnapshot: Sendable {
    var isInputSwitchEnabled: Bool
    var isRedDotQuitEnabled: Bool
    var isMouseGestureEnabled: Bool
    var reverseDesktopSwipe: Bool
    var gestureThreshold: Double
    var excludedBundleIDs: Set<String>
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

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "inputSwitchEnabled": true,
            "redDotQuitEnabled": true,
            "mouseGestureEnabled": true,
            "reverseDesktopSwipe": false,
            "gestureThreshold": 40.0
        ])
        _snapshot = SettingsSnapshot(
            isInputSwitchEnabled: d.bool(forKey: "inputSwitchEnabled"),
            isRedDotQuitEnabled: d.bool(forKey: "redDotQuitEnabled"),
            isMouseGestureEnabled: d.bool(forKey: "mouseGestureEnabled"),
            reverseDesktopSwipe: d.bool(forKey: "reverseDesktopSwipe"),
            gestureThreshold: d.double(forKey: "gestureThreshold"),
            excludedBundleIDs: Self.defaultExcludedBundleIDs
        )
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

    @Published var isRedDotQuitEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isRedDotQuitEnabled, forKey: "redDotQuitEnabled")
            RuntimeConfig.shared.update { $0.isRedDotQuitEnabled = isRedDotQuitEnabled }
        }
    }

    @Published var isMouseGestureEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMouseGestureEnabled, forKey: "mouseGestureEnabled")
            RuntimeConfig.shared.update { $0.isMouseGestureEnabled = isMouseGestureEnabled }
        }
    }

    @Published var reverseDesktopSwipe: Bool {
        didSet {
            UserDefaults.standard.set(reverseDesktopSwipe, forKey: "reverseDesktopSwipe")
            RuntimeConfig.shared.update { $0.reverseDesktopSwipe = reverseDesktopSwipe }
        }
    }

    @Published var gestureThreshold: Double {
        didSet {
            UserDefaults.standard.set(gestureThreshold, forKey: "gestureThreshold")
            RuntimeConfig.shared.update { $0.gestureThreshold = gestureThreshold }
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
        self.isRedDotQuitEnabled = snap.isRedDotQuitEnabled
        self.isMouseGestureEnabled = snap.isMouseGestureEnabled
        self.reverseDesktopSwipe = snap.reverseDesktopSwipe
        self.gestureThreshold = snap.gestureThreshold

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
        guard let url = URL(string: urlString) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(url, configuration: config) { _, error in
            if error != nil {
                DispatchQueue.main.async {
                    if let fallback = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
                        NSWorkspace.shared.open(fallback)
                    }
                }
            }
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
