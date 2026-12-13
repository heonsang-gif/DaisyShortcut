import AppKit
import SwiftUI
import ApplicationServices
import IOKit.hid

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure background menu-bar agent (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        setupPopover()

        // Start core engines
        _ = InputSwitcher.shared
        _ = RedDotQuitter.shared
        startEngines()

        // Poll gently every 2s until both permissions are granted, then stop polling to keep 0% idle CPU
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

    func applicationWillTerminate(_ notification: Notification) {
        EventTapManager.shared.stop()
        LogitechPopHandler.shared.stop()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            if let img = Bundle.main.image(forResource: "MenuBarIcon") {
                img.size = NSSize(width: 18, height: 18)
                img.isTemplate = false // Keep blue daisy color
                button.image = img
            } else {
                button.image = NSImage(systemSymbolName: "command.circle.fill", accessibilityDescription: "Daisy Shortcut")
            }
            button.toolTip = "Daisy Shortcut"
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
    }

    private func setupPopover() {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        popover = pop
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            AppState.shared.refreshPermissions()
            let view = PopoverView(
                state: AppState.shared,
                onReconnectMouse: {
                    LogitechPopHandler.shared.start()
                },
                onRetryEventTap: { [weak self] in
                    self?.startEngines()
                    self?.startPermissionPollingIfNeeded()
                },
                onDismissPopover: { [weak self] in
                    self?.popover.performClose(nil)
                },
                onRelaunch: {
                    AppState.shared.relaunchApp()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
            popover.contentViewController = NSHostingController(rootView: view)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        // Unload SwiftUI view hierarchy when closed to keep memory footprint minimal
        popover.contentViewController = nil
    }

    private func startEngines() {
        AppState.shared.refreshPermissions()
        _ = EventTapManager.shared.start()
        LogitechPopHandler.shared.start()
    }
}
