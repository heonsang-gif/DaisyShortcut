import Foundation
import CoreGraphics

/// Single high-priority CGEventTap handling keyboard & mouse events with near-zero latency.
final class EventTapManager: @unchecked Sendable {
    static let shared = EventTapManager()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private var consumedSmartWheelDown = false
    private var consumedSideButtons: Set<Int64> = []
    private let lock = NSLock()

    private init() {}

    @discardableResult
    func start() -> Bool {
        stop()

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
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

            // 1. Configurable key -> EN/KR
            if InputSwitcher.shared.handleEvent(type: type, event: event) {
                return nil
            }

            // 1b. Windows-style Control + C / V / X and Control + Shift + V
            if type == .keyDown || type == .keyUp {
                WindowsShortcutHandler.shared.handleEvent(type: type, event: event)
            }

            // 2. Green Button -> Maximize & Red Close Button -> Quit Instance (last window)
            if type == .leftMouseDown || type == .leftMouseUp {
                if GreenDotMaximizer.shared.handleEvent(type: type, event: event) {
                    return nil
                }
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

            // 4. Mouse scroll wheel direction (affects discrete mouse wheel only; Trackpad stays untouched)
            if type == .scrollWheel && event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
                let snap = RuntimeConfig.shared.snapshot
                if snap.naturalMouseScrolling != snap.systemNaturalScrolling {
                    let delta1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                    let ptDelta1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                    let fixedDelta1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -delta1)
                    event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -ptDelta1)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedDelta1)
                }
            }

            // 5. SmartWheel / Middle Click button & Mouse Side Buttons (Back / Forward)
            if type == .otherMouseDown || type == .otherMouseUp {
                let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
                let snap = RuntimeConfig.shared.snapshot

                if buttonNumber == 2 {
                    if type == .otherMouseDown {
                        if snap.isSmartWheelActionEnabled && snap.smartWheelAction != .middleClick {
                            mgr.lock.withLock { mgr.consumedSmartWheelDown = true }
                            let action = snap.smartWheelAction
                            Task { @MainActor in
                                WindowNavigator.performSmartWheelAction(action)
                            }
                            return nil
                        } else {
                            mgr.lock.withLock { mgr.consumedSmartWheelDown = false }
                        }
                    } else {
                        let shouldConsume = mgr.lock.withLock { () -> Bool in
                            if mgr.consumedSmartWheelDown {
                                mgr.consumedSmartWheelDown = false
                                return true
                            }
                            return false
                        }
                        if shouldConsume {
                            return nil
                        }
                    }
                } else if buttonNumber == 3 || buttonNumber == 4 {
                    if type == .otherMouseDown {
                        if snap.isMouseSideButtonsEnabled {
                            mgr.lock.withLock { _ = mgr.consumedSideButtons.insert(buttonNumber) }
                            DispatchQueue.main.async {
                                if buttonNumber == 3 {
                                    WindowNavigator.navigateBack()
                                } else {
                                    WindowNavigator.navigateForward()
                                }
                            }
                            return nil
                        } else {
                            mgr.lock.withLock { _ = mgr.consumedSideButtons.remove(buttonNumber) }
                        }
                    } else {
                        let shouldConsume = mgr.lock.withLock {
                            mgr.consumedSideButtons.remove(buttonNumber) != nil
                        }
                        if shouldConsume {
                            return nil
                        }
                    }
                }
            }

            return Unmanaged.passUnretained(event)
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let createdTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: selfPtr
        )
        guard let tap = createdTap else {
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
