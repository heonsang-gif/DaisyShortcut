import Foundation
import AppKit
import Carbon
import CoreGraphics

/// Remaps Windows-style Control + C / V / X and Control + Shift + V to their macOS equivalents:
///   - Control + C         -> Command + C (Copy)
///   - Control + V         -> Command + V (Paste)
///   - Control + X         -> Command + X (Cut)
///   - Control + Shift + V -> Command + Option + Shift + V (Paste and Match Style)
///
/// Automatically bypassed in terminal apps so Control + C (SIGINT) and terminal control chords work normally.
final class WindowsShortcutHandler: @unchecked Sendable {
    static let shared = WindowsShortcutHandler()

    private let lock = NSLock()
    private var frontmostBundleID: String = ""
    private var remappedKeyFlags: [Int: CGEventFlags] = [:]

    private init() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateFrontmostApp(NSWorkspace.shared.frontmostApplication)
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.updateFrontmostApp(app ?? NSWorkspace.shared.frontmostApplication)
            }
        }
    }

    private func updateFrontmostApp(_ app: NSRunningApplication?) {
        let bundleID = app?.bundleIdentifier ?? ""
        lock.withLock {
            frontmostBundleID = bundleID
        }
    }

    /// Inspects and remaps matching Control+C/V/X and Control+Shift+V events in-place.
    func handleEvent(type: CGEventType, event: CGEvent) {
        guard type == .keyDown || type == .keyUp else { return }

        let snap = RuntimeConfig.shared.snapshot
        guard snap.isWindowsCopyPasteEnabled else {
            if type == .keyUp {
                lock.withLock { remappedKeyFlags.removeAll() }
            }
            return
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == kVK_ANSI_C || keyCode == kVK_ANSI_V || keyCode == kVK_ANSI_X else {
            return
        }

        if type == .keyUp {
            let savedFlags: CGEventFlags? = lock.withLock {
                remappedKeyFlags.removeValue(forKey: keyCode)
            }
            if let savedFlags {
                event.flags = savedFlags
            }
            return
        }

        // Skip terminal emulators so Ctrl+C (SIGINT), Ctrl+V, Ctrl+X keep native terminal behavior.
        let activeBundle = lock.withLock { frontmostBundleID }
        if snap.terminalBundleIDs.contains(activeBundle) {
            return
        }

        let flags = event.flags
        guard flags.contains(.maskControl),
              !flags.contains(.maskCommand),
              !flags.contains(.maskAlternate) else {
            return
        }

        let hasShift = flags.contains(.maskShift)
        let targetFlags: CGEventFlags

        if keyCode == kVK_ANSI_V && hasShift {
            // Control + Shift + V -> Command + Option + Shift + V (Paste and Match Style)
            targetFlags = [.maskCommand, .maskAlternate, .maskShift]
        } else if !hasShift {
            // Control + C / V / X -> Command + C / V / X
            targetFlags = [.maskCommand]
        } else {
            return
        }

        event.flags = targetFlags
        lock.withLock {
            remappedKeyFlags[keyCode] = targetFlags
        }
    }
}
