import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

/// Quits an application instance when its last remaining window is closed via the top-left red dot.
/// Multi-window safe: if Chrome (or any app) has 2+ windows open, only the clicked window closes.
final class RedDotQuitter: @unchecked Sendable {
    static let shared = RedDotQuitter()

    private let lock = NSLock()
    private var pendingPid: pid_t?
    private let workQueue = DispatchQueue(label: "com.heonsang.DaisyShortcut.redDot", qos: .userInteractive)

    private init() {}

    func handleEvent(type: CGEventType, event: CGEvent) {
        guard RuntimeConfig.shared.snapshot.isRedDotQuitEnabled else {
            lock.withLock { pendingPid = nil }
            return
        }

        let location = event.location
        switch type {
        case .leftMouseDown:
            // Inspect AX element off the event tap thread so mouse clicks never stall
            workQueue.async { [weak self] in
                let hitPid = self?.closeButtonPid(at: location)
                self?.lock.withLock {
                    self?.pendingPid = hitPid
                }
            }

        case .leftMouseUp:
            let candidatePid: pid_t? = lock.withLock {
                let p = pendingPid
                pendingPid = nil
                return p
            }
            guard let pid = candidatePid else { return }

            workQueue.async { [weak self] in
                guard let self else { return }
                // Confirm release is still on the close button of the same app (cancels if user dragged away)
                guard self.closeButtonPid(at: location) == pid else { return }

                // Check exclusion list
                guard let app = NSRunningApplication(processIdentifier: pid) else { return }
                if let bundleID = app.bundleIdentifier,
                   RuntimeConfig.shared.snapshot.excludedBundleIDs.contains(bundleID) {
                    return
                }

                // Wait briefly (~90ms) for the window close to finish (or for an unsaved-document sheet to appear).
                // If 0 standard windows remain for this exact PID, terminate this app instance cleanly.
                self.workQueue.asyncAfter(deadline: .now() + 0.09) {
                    guard !app.isTerminated else { return }
                    let remaining = self.standardWindowCount(for: pid)
                    if remaining == 0 {
                        DispatchQueue.main.async {
                            app.terminate()
                        }
                    }
                }
            }

        default:
            break
        }
    }

    private func closeButtonPid(at point: CGPoint) -> pid_t? {
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        guard result == .success, let el = element else { return nil }

        var subroleVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleVal) == .success,
              let subrole = subroleVal as? String,
              subrole == kAXCloseButtonSubrole else {
            return nil
        }

        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    private func standardWindowCount(for pid: pid_t) -> Int {
        let appElement = AXUIElementCreateApplication(pid)
        var windowsVal: CFTypeRef?
        let res = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsVal)
        guard res == .success, let windows = windowsVal as? [AXUIElement] else {
            // If AX cannot query windows (e.g. app already closing or inaccessible), do not force quit
            return 1
        }

        var count = 0
        for win in windows {
            var roleVal: CFTypeRef?
            var subroleVal: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &roleVal)
            _ = AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleVal)

            let role = roleVal as? String ?? ""
            let subrole = subroleVal as? String ?? ""

            // Count standard windows & dialogs (ignore invisible helpers / floating tooltips)
            if role == kAXWindowRole && (subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole.isEmpty) {
                count += 1
            }
        }
        return count
    }
}
