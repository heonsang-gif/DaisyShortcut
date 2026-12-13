import AppKit
import ApplicationServices
import IOKit.hid

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure background menu-bar agent (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        // Start core engines
        _ = InputSwitcher.shared
        _ = RedDotQuitter.shared
        startEngines()

        // Poll gently every 2s until both permissions are granted, then stop polling to keep 0% idle CPU
        startPermissionPollingIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        permissionTimer = nil
        EventTapManager.shared.stop()
        LogitechPopHandler.shared.stop()
    }

    func retryEngines() {
        startEngines()
        startPermissionPollingIfNeeded()
    }

    private func startPermissionPollingIfNeeded() {
        guard permissionTimer == nil else { return }
        guard !AppState.shared.hasAccessibilityPermission || !AppState.shared.hasInputMonitoringPermission else { return }

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                AppState.shared.refreshPermissions()
                if AppState.shared.hasAccessibilityPermission && !EventTapManager.shared.isRunning {
                    _ = EventTapManager.shared.start()
                }
                if AppState.shared.hasAccessibilityPermission && AppState.shared.hasInputMonitoringPermission {
                    LogitechPopHandler.shared.start()
                    self.permissionTimer?.invalidate()
                    self.permissionTimer = nil
                }
            }
        }
    }

    private func startEngines() {
        AppState.shared.refreshPermissions()
        _ = EventTapManager.shared.start()
        LogitechPopHandler.shared.start()
    }
}
