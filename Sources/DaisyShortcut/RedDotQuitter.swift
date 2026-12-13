import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

/// Quits an application instance when its last remaining window is closed via the top-left red dot.
/// Multi-window safe: if Chrome (or any app) has 2+ windows open (including other Spaces or minimized),
/// only the clicked window closes.
final class RedDotQuitter: @unchecked Sendable {
    static let shared = RedDotQuitter()

    private let logger = Logger(subsystem: "com.heonsang.DaisyShortcut", category: "RedDotQuitter")

    private struct PendingClick {
        let pid: pid_t
        let bundleID: String
        let buttonFrame: CGRect
        let initialAXWindowCount: Int
        let initialOnScreenCount: Int
    }

    private var pendingClick: PendingClick?
    private let workQueue = DispatchQueue(label: "com.heonsang.DaisyShortcut.redDot", qos: .userInteractive)

    private init() {}

    func handleEvent(type: CGEventType, event: CGEvent) {
        guard RuntimeConfig.shared.snapshot.isRedDotQuitEnabled else {
            workQueue.async { [weak self] in
                self?.pendingClick = nil
            }
            return
        }

        let location = event.location
        switch type {
        case .leftMouseDown:
            workQueue.async { [weak self] in
                guard let self else { return }
                guard let hit = self.closeButtonHit(at: location) else {
                    self.pendingClick = nil
                    return
                }

                guard let app = NSRunningApplication(processIdentifier: hit.pid) else {
                    self.pendingClick = nil
                    return
                }
                let bundleID = app.bundleIdentifier ?? ""
                if RuntimeConfig.shared.snapshot.excludedBundleIDs.contains(bundleID) {
                    self.pendingClick = nil
                    return
                }

                let axCount = self.standardAXWindowCount(for: hit.pid)
                let onScreenCount = self.onScreenWindowCount(for: hit.pid)
                self.logger.notice("mouseDown on close button: pid=\(hit.pid) bundle=\(bundleID, privacy: .public) axCount=\(axCount) onScreen=\(onScreenCount)")

                self.pendingClick = PendingClick(
                    pid: hit.pid,
                    bundleID: bundleID,
                    buttonFrame: hit.frame,
                    initialAXWindowCount: axCount,
                    initialOnScreenCount: onScreenCount
                )
            }

        case .leftMouseUp:
            workQueue.async { [weak self] in
                guard let self, let pending = self.pendingClick else { return }
                self.pendingClick = nil

                // Cancel if the user dragged away from the red close button before releasing.
                if !pending.buttonFrame.isEmpty {
                    let hitRect = pending.buttonFrame.insetBy(dx: -10, dy: -10)
                    guard hitRect.contains(location) else {
                        self.logger.notice("mouseUp dragged away from close button; cancelling")
                        return
                    }
                }

                // Multi-window safe: if more than one window was open (across all Spaces / minimized), do not quit.
                guard pending.initialAXWindowCount <= 1 && pending.initialOnScreenCount <= 1 else {
                    self.logger.notice("multi-window app (ax=\(pending.initialAXWindowCount), onScreen=\(pending.initialOnScreenCount)); skipping quit")
                    return
                }

                self.checkAndTerminateIfEmpty(pid: pending.pid, bundleID: pending.bundleID, delay: 0.25, retriesRemaining: 2)
            }

        default:
            break
        }
    }

    private func checkAndTerminateIfEmpty(pid: pid_t, bundleID: String, delay: TimeInterval, retriesRemaining: Int) {
        workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }

            let remainingAX = self.standardAXWindowCount(for: pid)
            let remainingOnScreen = self.onScreenWindowCount(for: pid)
            self.logger.notice("post-close check pid=\(pid) bundle=\(bundleID, privacy: .public): remainingAX=\(remainingAX) remainingOnScreen=\(remainingOnScreen)")

            // Quit if all AX windows closed OR the last on-screen window closed/hid (handles Electron/Catalyst apps like WhatsApp/Notion/Spotify).
            // Unsaved-document sheets keep the parent window on-screen (remainingOnScreen >= 1), so they are never interrupted.
            if remainingAX == 0 || remainingOnScreen == 0 {
                self.logger.notice("terminating pid=\(pid) bundle=\(bundleID, privacy: .public)")
                DispatchQueue.main.async {
                    app.terminate()
                }
            } else if retriesRemaining > 0 {
                self.checkAndTerminateIfEmpty(pid: pid, bundleID: bundleID, delay: 0.30, retriesRemaining: retriesRemaining - 1)
            }
        }
    }

    // MARK: - Close Button Detection

    private func closeButtonHit(at point: CGPoint) -> (pid: pid_t, frame: CGRect)? {
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        guard result == .success, let el = element else { return nil }

        // 1. Direct match on the element or up to 2 ancestor levels
        if let closeButton = resolveCloseButton(from: el) {
            var pid: pid_t = 0
            if AXUIElementGetPid(closeButton, &pid) == .success, pid > 0 {
                return (pid, elementFrame(closeButton) ?? .zero)
            }
        }

        // 2. Fallback: find the enclosing AXWindow and check its kAXCloseButtonAttribute frame
        var pid: pid_t = 0
        guard AXUIElementGetPid(el, &pid) == .success, pid > 0 else { return nil }
        if let win = enclosingWindow(from: el),
           let closeBtn = windowCloseButton(of: win),
           let frame = elementFrame(closeBtn),
           frame.insetBy(dx: -4, dy: -4).contains(point) {
            return (pid, frame)
        }

        return nil
    }

    private func resolveCloseButton(from element: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = element
        for _ in 0..<3 {
            guard let el = current else { break }
            if isCloseButton(el) {
                return el
            }
            var parentVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentVal) == .success,
               let parentVal,
               CFGetTypeID(parentVal) == AXUIElementGetTypeID() {
                current = unsafeDowncast(parentVal, to: AXUIElement.self)
            } else {
                break
            }
        }
        return nil
    }

    private func enclosingWindow(from element: AXUIElement) -> AXUIElement? {
        var winVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &winVal) == .success,
           let winVal,
           CFGetTypeID(winVal) == AXUIElementGetTypeID() {
            return unsafeDowncast(winVal, to: AXUIElement.self)
        }
        var roleVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleVal) == .success,
           (roleVal as? String) == kAXWindowRole {
            return element
        }
        return nil
    }

    private func windowCloseButton(of window: AXUIElement) -> AXUIElement? {
        var btnVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &btnVal) == .success,
           let btnVal,
           CFGetTypeID(btnVal) == AXUIElementGetTypeID() {
            return unsafeDowncast(btnVal, to: AXUIElement.self)
        }
        return nil
    }

    private func isCloseButton(_ el: AXUIElement) -> Bool {
        var subroleVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleVal) == .success,
           let subrole = subroleVal as? String,
           subrole == kAXCloseButtonSubrole {
            return true
        }
        return false
    }

    private func elementFrame(_ el: AXUIElement) -> CGRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posVal) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeVal) == .success,
              let posAX = posVal, let sizeAX = sizeVal,
              CFGetTypeID(posAX) == AXValueGetTypeID(),
              CFGetTypeID(sizeAX) == AXValueGetTypeID() else {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        let posOK = AXValueGetValue(unsafeDowncast(posAX, to: AXValue.self), .cgPoint, &origin)
        let sizeOK = AXValueGetValue(unsafeDowncast(sizeAX, to: AXValue.self), .cgSize, &size)
        guard posOK && sizeOK else { return nil }
        return CGRect(origin: origin, size: size)
    }

    // MARK: - Window Counting

    private func onScreenWindowCount(for pid: pid_t) -> Int {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return 1
        }
        var count = 0
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0 else {
                continue
            }
            let alpha = (w[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }

            if let bounds = w[kCGWindowBounds as String] as? [String: Any],
               let width = bounds["Width"] as? Double,
               let height = bounds["Height"] as? Double,
               width <= 50 || height <= 50 {
                // Skip tiny menu-bar / helper / strip windows
                continue
            }
            count += 1
        }
        return count
    }

    private func standardAXWindowCount(for pid: pid_t) -> Int {
        let appElement = AXUIElementCreateApplication(pid)
        var windowsVal: CFTypeRef?
        let res = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsVal)
        if res == .noValue {
            return 0
        }
        guard res == .success, let windows = windowsVal as? [AXUIElement] else {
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

            guard role == kAXWindowRole,
                  subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole.isEmpty else {
                continue
            }

            if let frame = elementFrame(win), frame.width <= 50 || frame.height <= 50 {
                continue
            }

            count += 1
        }
        return count
    }
}
