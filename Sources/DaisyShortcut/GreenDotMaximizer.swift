import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

/// Intercepts clicks on a window's green traffic-light button and toggles Windows-style
/// Maximize / Restore (filling the screen's visible frame) instead of entering macOS Full Screen.
/// Holding Option (or any modifier) or clicking while already in Full Screen passes through normally.
final class GreenDotMaximizer: @unchecked Sendable {
    static let shared = GreenDotMaximizer()

    private let logger = Logger(subsystem: "com.heonsang.DaisyShortcut", category: "GreenDotMaximizer")

    private struct PendingClick {
        let window: AXUIElement
        let button: AXUIElement
        let buttonFrame: CGRect
    }

    private struct SavedFrame {
        let window: AXUIElement
        let frame: CGRect
    }

    private let lock = NSLock()
    private var pendingClick: PendingClick?
    private var savedFrames: [SavedFrame] = []
    private let workQueue = DispatchQueue(label: "com.heonsang.DaisyShortcut.greenDot", qos: .userInteractive)
    private let systemWide: AXUIElement

    private init() {
        let el = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(el, 0.05)
        self.systemWide = el
    }

    /// Returns `true` if the event was consumed (green button click intercepted).
    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard RuntimeConfig.shared.snapshot.isGreenDotMaximizeEnabled else {
            lock.withLock { pendingClick = nil }
            return false
        }

        let location = event.location
        switch type {
        case .leftMouseDown:
            // Let modifier-clicks (e.g. Option+Click) pass through natively.
            let blockingMods: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl, .maskShift]
            guard event.flags.intersection(blockingMods).isEmpty else {
                lock.withLock { pendingClick = nil }
                return false
            }

            guard let hit = greenButtonHit(at: location) else {
                lock.withLock { pendingClick = nil }
                return false
            }

            // If the window is already in macOS Full Screen, let the click exit Full Screen natively.
            if isWindowFullScreen(hit.window) {
                lock.withLock { pendingClick = nil }
                return false
            }

            lock.withLock {
                pendingClick = PendingClick(
                    window: hit.window,
                    button: hit.button,
                    buttonFrame: hit.frame
                )
            }
            return true

        case .leftMouseUp:
            let pending: PendingClick? = lock.withLock {
                defer { pendingClick = nil }
                return pendingClick
            }
            guard let pending else { return false }

            // Cancel if the user dragged away from the green button before releasing.
            if !pending.buttonFrame.isEmpty {
                let hitRect = pending.buttonFrame.insetBy(dx: -10, dy: -10)
                guard hitRect.contains(location) else {
                    return true
                }
            }

            workQueue.async { [weak self] in
                self?.toggleMaximize(window: pending.window, button: pending.button)
            }
            return true

        default:
            return false
        }
    }

    // MARK: - Maximize / Restore

    private func toggleMaximize(window: AXUIElement, button: AXUIElement) {
        let visibleFrames = screenVisibleFramesInAXCoordinates()
        guard !visibleFrames.isEmpty else {
            fallbackZoom(button: button)
            return
        }

        guard let currentFrame = elementFrame(window) else {
            fallbackZoom(button: button)
            return
        }

        let targetScreenFrame = bestScreenFrame(for: currentFrame, from: visibleFrames)

        if isApproximatelyEqual(currentFrame, targetScreenFrame, tolerance: 14) {
            // Already maximized -> restore saved frame if we have one
            if let restored = popSavedFrame(for: window) {
                if !applyWindowFrame(restored, to: window) {
                    fallbackZoom(button: button)
                }
            } else {
                fallbackZoom(button: button)
            }
        } else {
            saveFrame(currentFrame, for: window)
            if !applyWindowFrame(targetScreenFrame, to: window) {
                fallbackZoom(button: button)
            }
        }
    }

    private func applyWindowFrame(_ rect: CGRect, to window: AXUIElement) -> Bool {
        var pos = rect.origin
        var size = rect.size
        guard let posVal = AXValueCreate(.cgPoint, &pos),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return false
        }

        let posRes = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        let sizeRes = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        // Re-apply position in case macOS clamped origin before the new size took effect.
        if posRes == .success && sizeRes == .success {
            _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
            return true
        }
        logger.debug("applyWindowFrame failed: pos=\(posRes.rawValue) size=\(sizeRes.rawValue)")
        return false
    }

    private func fallbackZoom(button: AXUIElement) {
        _ = AXUIElementPerformAction(button, "AXZoomWindow" as CFString)
    }

    private func screenVisibleFramesInAXCoordinates() -> [CGRect] {
        var rects: [CGRect] = []
        DispatchQueue.main.sync {
            let screens = NSScreen.screens
            guard let primaryHeight = screens.first?.frame.height else { return }
            rects = screens.map { screen in
                let vf = screen.visibleFrame
                return CGRect(
                    x: vf.origin.x,
                    y: primaryHeight - vf.maxY,
                    width: vf.width,
                    height: vf.height
                )
            }
        }
        return rects
    }

    private func bestScreenFrame(for windowFrame: CGRect, from screens: [CGRect]) -> CGRect {
        let center = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        if let containing = screens.first(where: { $0.contains(center) }) {
            return containing
        }
        var best = screens[0]
        var bestArea: CGFloat = -1
        for rect in screens {
            let inter = windowFrame.intersection(rect)
            let area = inter.isNull ? 0 : (inter.width * inter.height)
            if area > bestArea {
                bestArea = area
                best = rect
            }
        }
        return best
    }

    private func isApproximatelyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat) -> Bool {
        abs(a.origin.x - b.origin.x) <= tolerance &&
        abs(a.origin.y - b.origin.y) <= tolerance &&
        abs(a.size.width - b.size.width) <= tolerance &&
        abs(a.size.height - b.size.height) <= tolerance
    }

    private func saveFrame(_ frame: CGRect, for window: AXUIElement) {
        lock.withLock {
            savedFrames.removeAll { CFEqual($0.window, window) }
            savedFrames.append(SavedFrame(window: window, frame: frame))
            if savedFrames.count > 40 {
                savedFrames.removeFirst(savedFrames.count - 40)
            }
        }
    }

    private func popSavedFrame(for window: AXUIElement) -> CGRect? {
        lock.withLock {
            guard let idx = savedFrames.firstIndex(where: { CFEqual($0.window, window) }) else {
                return nil
            }
            return savedFrames.remove(at: idx).frame
        }
    }

    // MARK: - Green Button Detection

    private func greenButtonHit(at point: CGPoint) -> (window: AXUIElement, button: AXUIElement, frame: CGRect)? {
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        guard result == .success, let el = element else { return nil }

        // 1. Direct match on the element or up to 2 ancestor levels
        if let greenBtn = resolveGreenButton(from: el),
           let win = enclosingWindow(from: greenBtn) ?? enclosingWindow(from: el) {
            return (win, greenBtn, elementFrame(greenBtn) ?? .zero)
        }

        // 2. Fallback: find the enclosing AXWindow and check its green button frame
        if let win = enclosingWindow(from: el),
           let greenBtn = windowGreenButton(of: win),
           let frame = elementFrame(greenBtn),
           frame.insetBy(dx: -4, dy: -4).contains(point) {
            return (win, greenBtn, frame)
        }

        return nil
    }

    private func resolveGreenButton(from element: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = element
        for _ in 0..<3 {
            guard let el = current else { break }
            if isGreenButton(el) {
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

    private func isGreenButton(_ el: AXUIElement) -> Bool {
        var subroleVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subroleVal) == .success,
           let subrole = subroleVal as? String,
           subrole == kAXFullScreenButtonSubrole || subrole == kAXZoomButtonSubrole {
            return true
        }
        return false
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

    private func windowGreenButton(of window: AXUIElement) -> AXUIElement? {
        for attr in [kAXFullScreenButtonAttribute, kAXZoomButtonAttribute] {
            var btnVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, attr as CFString, &btnVal) == .success,
               let btnVal,
               CFGetTypeID(btnVal) == AXUIElementGetTypeID() {
                return unsafeDowncast(btnVal, to: AXUIElement.self)
            }
        }
        return nil
    }

    private func isWindowFullScreen(_ window: AXUIElement) -> Bool {
        var fsVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fsVal) == .success,
           let isFS = fsVal as? Bool {
            return isFS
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
}
