import SwiftUI
import AppKit

@main
struct DaisyShortcutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            PopoverView(
                state: state,
                onReconnectMouse: {
                    LogitechPopHandler.shared.start()
                },
                onRetryEventTap: {
                    appDelegate.retryEngines()
                },
                onRelaunch: {
                    state.relaunchApp()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        } label: {
            if let icon = Self.menuBarIcon() {
                Image(nsImage: icon)
                    .renderingMode(.original)
            } else {
                Image(systemName: "command.circle.fill")
            }
        }
        .menuBarExtraStyle(.window)
    }

    private static func menuBarIcon() -> NSImage? {
        guard let img = Bundle.main.image(forResource: "MenuBarIcon") else { return nil }
        let resized = img.copy() as? NSImage ?? img
        resized.size = NSSize(width: 18, height: 18)
        resized.isTemplate = false
        return resized
    }
}
