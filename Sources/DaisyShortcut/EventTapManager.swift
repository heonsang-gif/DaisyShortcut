import Foundation
import CoreGraphics

/// Single high-priority CGEventTap handling keyboard & mouse events with near-zero latency.
final class EventTapManager: @unchecked Sendable {
    static let shared = EventTapManager()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private let lock = NSLock()

    private init() {}

    @discardableResult
    func start() -> Bool {
        stop()

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let mgr = Unmanaged<EventTapManager>.fromOpaque(refcon).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = mgr.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            // 1. Left Command -> EN/KR
            InputSwitcher.shared.handleEvent(type: type, event: event)

            // 2. Red Close Button -> Quit Instance (last window)
            if type == .leftMouseDown || type == .leftMouseUp {
                RedDotQuitter.shared.handleEvent(type: type, event: event)
            }

            // 3. Logitech POP Mouse gesture movement delta
            if type == .mouseMoved || type == .leftMouseDragged || type == .rightMouseDragged || type == .otherMouseDragged {
                let dx = event.getDoubleValueField(.mouseEventDeltaX)
                let dy = event.getDoubleValueField(.mouseEventDeltaY)
                if dx != 0 || dy != 0 {
                    LogitechPopHandler.shared.handleMouseMove(dx: dx, dy: dy)
                }
            }

            return Unmanaged.passUnretained(event)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        lock.withLock {
            self.eventTap = tap
            self.runLoopSource = source
        }

        let thread = Thread { [weak self] in
            guard let self, let src = self.runLoopSource else { return }
            let rl = CFRunLoopGetCurrent()
            self.lock.withLock { self.tapRunLoop = rl }
            CFRunLoopAddSource(rl, src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "com.heonsang.DaisyShortcut.EventTap"
        thread.qualityOfService = .userInteractive
        lock.withLock { self.tapThread = thread }
        thread.start()
        return true
    }

    func stop() {
        lock.withLock {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            if let rl = tapRunLoop {
                if let src = runLoopSource {
                    CFRunLoopRemoveSource(rl, src, .commonModes)
                }
                CFRunLoopStop(rl)
            }
            eventTap = nil
            runLoopSource = nil
            tapRunLoop = nil
            tapThread = nil
        }
    }

    var isRunning: Bool {
        lock.withLock { eventTap != nil }
    }
}
