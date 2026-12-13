import Foundation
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

    @Published var launchAtLogin: Bool = false
    @Published var hasAccessibilityPermission: Bool = false
    @Published var hasInputMonitoringPermission: Bool = false
    @Published var connectedMouseName: String? = nil

    private init() {
        let snap = RuntimeConfig.shared.snapshot
        self.isInputSwitchEnabled = snap.isInputSwitchEnabled
        self.isRedDotQuitEnabled = snap.isRedDotQuitEnabled
        self.isMouseGestureEnabled = snap.isMouseGestureEnabled
        self.reverseDesktopSwipe = snap.reverseDesktopSwipe
        self.gestureThreshold = snap.gestureThreshold
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        refreshPermissions()
    }

    func refreshPermissions() {
        hasAccessibilityPermission = AXIsProcessTrusted()
        hasInputMonitoringPermission = (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}
