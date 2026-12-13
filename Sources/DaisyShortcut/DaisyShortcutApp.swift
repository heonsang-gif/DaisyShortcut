import SwiftUI
import AppKit

@main
struct DaisyShortcutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private static let cachedMenuBarIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
              let img = NSImage(contentsOf: url) else {
            return nil
        }
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = false
        return img
    }()

    var body: some Scene {
        MenuBarExtra {
            PopoverView(
                state: AppState.shared,
                onReconnectMouse: {
                    LogitechPopHandler.shared.start()
                },
                onRetryEventTap: {
                    appDelegate.retryEngines()
                },
                onRelaunch: {
                    AppState.shared.relaunchApp()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        } label: {
            if let icon = Self.cachedMenuBarIcon {
                Image(nsImage: icon)
                    .renderingMode(.original)
            } else {
                Image(systemName: "command.circle.fill")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
