import Foundation
import AppKit
import ApplicationServices
import CoreGraphics

/// Quits an application instance when its last remaining window is closed via the top-left red dot.
/// Multi-window safe: if Chrome (or any app) has 2+ windows open, only the clicked window closes.
final class RedDotQuitter: @unchecked Sendable {
    static let shared = RedDotQuitter()

    private struct PendingClick {
        let pid: pid_t
        let buttonFrame: CGRect
        let initialWindowCount: Int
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
            // Inspect AX element on serial workQueue so mouse clicks never stall
            // and .leftMouseUp is guaranteed to see the result in order.
            workQueue.async { [weak self] in
                guard let self else { return }
                guard let hit = self.closeButtonHit(at: location) else {
                    self.pendingClick = nil
                    return
                }

                // Skip excluded system apps (Finder, Dock, etc.)
                if let app = NSRunningApplication(processIdentifier: hit.pid),
                   let bundleID = app.bundleIdentifier,
                   RuntimeConfig.shared.snapshot.excludedBundleIDs.contains(bundleID) {
                    self.pendingClick = nil
                    return
                }

                let initialCount = self.standardWindowCount(for: hit.pid)
                self.pendingClick = PendingClick(
                    pid: hit.pid,
                    buttonFrame: hit.frame,
                    initialWindowCount: initialCount
                )
            }

        case .leftMouseUp:
            workQueue.async { [weak self] in
                guard let self, let pending = self.pendingClick else { return }
                self.pendingClick = nil

                // Cancel if the user dragged away from the red close button before releasing.
                if !pending.buttonFrame.isEmpty {
                    let hitRect = pending.buttonFrame.insetBy(dx: -8, dy: -8)
                    guard hitRect.contains(location) else { return }
                }

                // Multi-window safe: if more than one window was open, only close this window.
                guard pending.initialWindowCount <= 1 else { return }

                let pid = pending.pid
                // Check after 250ms (and once more at 600ms for slower Electron/animated close transitions)
                self.checkAndTerminateIfEmpty(pid: pid, delay: 0.25, retriesRemaining: 1)
            }

        default:
            break
        }
    }

    private func checkAndTerminateIfEmpty(pid: pid_t, delay: TimeInterval, retriesRemaining: Int) {
        workQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }

            let remaining = self.standardWindowCount(for: pid)
            if remaining == 0 {
                DispatchQueue.main.async {
                    app.terminate()
                }
            } else if retriesRemaining > 0 {
                self.checkAndTerminateIfEmpty(pid: pid, delay: 0.35, retriesRemaining: retriesRemaining - 1)
            }
        }
    }

    private func closeButtonHit(at point: CGPoint) -> (pid: pid_t, frame: CGRect)? {
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        guard result == .success, let el = element else { return nil }

        guard let closeButton = resolveCloseButton(from: el) else { return nil }

        var pid: pid_t = 0
        guard AXUIElementGetPid(closeButton, &pid) == .success, pid > 0 else { return nil }

        let frame = elementFrame(closeButton) ?? .zero
        return (pid, frame)
    }

    private func resolveCloseButton(from element: AXUIElement) -> AXUIElement? {
        if isCloseButton(element) {
            return element
        }
        // Some custom titlebars nest a child element inside the AXCloseButton
        var parentVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentVal) == .success,
           let parentVal,
           CFGetTypeID(parentVal) == AXUIElementGetTypeID() {
            let parent = unsafeBitCast(parentVal, to: AXUIElement.self)
            if isCloseButton(parent) {
                return parent
            }
        }
        return nil
    }

    private func isCloseButton(_ el: AXUIElement) -> Bool {
        var subroleVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleVal) == .success,
              let subrole = subroleVal as? String else {
            return false
        }
        return subrole == kAXCloseButtonSubrole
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
        let posOK = AXValueGetValue(unsafeBitCast(posAX, to: AXValue.self), .cgPoint, &origin)
        let sizeOK = AXValueGetValue(unsafeBitCast(sizeAX, to: AXValue.self), .cgSize, &size)
        guard posOK && sizeOK else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func standardWindowCount(for pid: pid_t) -> Int {
        let appElement = AXUIElementCreateApplication(pid)
        var windowsVal: CFTypeRef?
        let res = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsVal)
        if res == .noValue {
            return 0
        }
        guard res == .success, let windows = windowsVal as? [AXUIElement] else {
            // If AX cannot query windows (e.g. app inaccessible), do not force quit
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
            guard role == kAXWindowRole,
                  subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole.isEmpty else {
                continue
            }

            // Ignore zero-size / 1px invisible helper windows common in Electron/Chromium apps
            if let frame = elementFrame(win), frame.width <= 1 || frame.height <= 1 {
                continue
            }

            count += 1
        }
        return count
    }
}
