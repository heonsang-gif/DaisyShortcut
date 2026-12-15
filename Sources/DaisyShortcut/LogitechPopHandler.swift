import Foundation
import IOKit
import IOKit.hid
import CoreGraphics
import OSLog

/// Direct IOKit HID / HID++ 2.0 handler for Logitech POP Mouse top gesture button.
/// Replaces Logi Options+ with near-zero resource usage and sub-millisecond response.
///
/// Gesture mapping:
///   - Click           -> Mission Control
///   - Hold + Move Up  -> Mission Control
///   - Hold + Move Dn  -> App Exposé
///   - Hold + Move L   -> Switch between desktops
///   - Hold + Move R   -> Switch between desktops
final class LogitechPopHandler: @unchecked Sendable {
    static let shared = LogitechPopHandler()

    private let logger = Logger(subsystem: "com.heonsang.DaisyShortcut", category: "LogitechPopHandler")
    private let lock = NSLock()
    private var manager: IOHIDManager?
    private var activeDevices: [IOHIDDevice: DeviceContext] = [:]

    private enum GestureDirection {
        case left, right, up, down
    }

    // Gesture tracking state (read/written from HID callback & CGEventTap)
    private var isGestureHeld = false
    private var gestureFired = false
    private var accumDX: Double = 0
    private var accumDY: Double = 0
    private var lastFiredDirection: GestureDirection?
    private var lastFiredTime: TimeInterval = 0
    private var lastMoveTime: TimeInterval = 0

    private let directionChangeCooldown: TimeInterval = 0.12
    private let sameDirectionCooldown: TimeInterval = 0.40
    private let movementIdleResetInterval: TimeInterval = 0.20

    private let logitechVendorID = 0x046D
    private let reportIDShort: UInt8 = 0x10 // 7 bytes
    private let reportIDLong: UInt8 = 0x11  // 20 bytes
    private let swID: UInt8 = 0x0D          // Software ID nibble for our HID++ queries

    // Known Logitech Top/Gesture/Emoji button Control IDs (CIDs)
    // 0x00C3 = Gesture button, 0x00D7 = Smart Shift / Top button, 0x00FD = Emoji/Top (POP Mouse),
    // 0x0190 = Emoji/Top (POP Mouse variant), 0x014B = Emoji, 0x00C4 = Gesture 2
    private let preferredGestureCIDs: Set<UInt16> = [0x00C3, 0x00D7, 0x00FD, 0x0190, 0x014B, 0x00C4]
    // Left, Right, Middle, Back, Forward (handled by macOS / EventTapManager, not Top Button)
    private let excludedButtonCIDs: Set<UInt16> = [0x0050, 0x0051, 0x0052, 0x0053, 0x0056]

    private final class DeviceContext {
        let device: IOHIDDevice
        let name: String
        let isBluetooth: Bool
        var deviceIndex: UInt8 = 0xFF
        var reprogFeatureIndex: UInt8?
        var divertedCIDs: Set<UInt16> = []
        let reportBuffer: UnsafeMutablePointer<UInt8>
        let reportBufferSize = 64
        var controlCount: UInt8 = 0
        var nextControlIndexToQuery: UInt8 = 0

        init(device: IOHIDDevice, name: String, isBluetooth: Bool) {
            self.device = device
            self.name = name
            self.isBluetooth = isBluetooth
            self.reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: reportBufferSize)
            self.reportBuffer.initialize(repeating: 0, count: reportBufferSize)
        }

        deinit {
            reportBuffer.deallocate()
        }
    }

    private init() {}

    func start() {
        stop()

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Match Logitech vendor-specific HID++ usage pages (0xFF43 for Bluetooth/Bolt, 0xFF00 for Unifying).
        // Must use kIOHIDDeviceUsagePageKey (matches any entry in DeviceUsagePairs), because BLE mice
        // like the Logi POP Mouse expose PrimaryUsagePage = 1 (Generic Desktop) with 0xFF43 in DeviceUsagePairs.
        let matching: [[String: Any]] = [
            [kIOHIDVendorIDKey: logitechVendorID, kIOHIDDeviceUsagePageKey: 0xFF43],
            [kIOHIDVendorIDKey: logitechVendorID, kIOHIDDeviceUsagePageKey: 0xFF00]
        ]
        IOHIDManagerSetDeviceMatchingMultiple(mgr, matching as CFArray)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let handler = Unmanaged<LogitechPopHandler>.fromOpaque(ctx).takeUnretainedValue()
            handler.onDeviceConnected(device)
        }, selfPtr)

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
            guard let ctx else { return }
            let handler = Unmanaged<LogitechPopHandler>.fromOpaque(ctx).takeUnretainedValue()
            handler.onDeviceRemoved(device)
        }, selfPtr)

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let openResult = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            logger.error("IOHIDManagerOpen failed: 0x\(String(openResult, radix: 16), privacy: .public)")
        }
        self.manager = mgr
    }

    func stop() {
        let removedContexts: [DeviceContext] = lock.withLock {
            let contexts = Array(activeDevices.values)
            activeDevices.removeAll()
            resetGestureStateLocked()
            return contexts
        }
        for devCtx in removedContexts {
            IOHIDDeviceRegisterInputReportCallback(devCtx.device, devCtx.reportBuffer, 0, nil, nil)
        }
        if let mgr = manager {
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        updateConnectedMouseStatus()
    }

    private func resetGestureStateLocked() {
        isGestureHeld = false
        gestureFired = false
        accumDX = 0
        accumDY = 0
        lastFiredDirection = nil
        lastFiredTime = 0
        lastMoveTime = 0
    }

    /// Called by EventTapManager on mouse movement events to track gesture direction while button is held.
    func handleMouseMove(dx: Double, dy: Double) {
        let snap = RuntimeConfig.shared.snapshot
        guard snap.isMouseGestureEnabled, snap.topButtonAction == .gestures else { return }

        let now = ProcessInfo.processInfo.systemUptime
        var actionToFire: (() -> Void)?

        lock.withLock {
            guard isGestureHeld else { return }

            if gestureFired {
                let elapsedSinceFire = now - lastFiredTime
                // Absorb immediate post-fire deceleration tail
                if elapsedSinceFire < directionChangeCooldown {
                    accumDX = 0
                    accumDY = 0
                    lastMoveTime = now
                    return
                }

                // Reset stale partial accumulation after a pause in movement
                if lastMoveTime > 0 && (now - lastMoveTime) > movementIdleResetInterval {
                    accumDX = 0
                    accumDY = 0
                }

                // If user reverses away from residual same-direction drift during cooldown, start fresh on that axis
                if elapsedSinceFire < sameDirectionCooldown, let lastDir = lastFiredDirection {
                    switch lastDir {
                    case .left where accumDX < 0 && dx > 0:
                        accumDX = 0
                    case .right where accumDX > 0 && dx < 0:
                        accumDX = 0
                    case .up where accumDY < 0 && dy > 0:
                        accumDY = 0
                    case .down where accumDY > 0 && dy < 0:
                        accumDY = 0
                    default:
                        break
                    }
                }
            } else if lastMoveTime > 0 && (now - lastMoveTime) > movementIdleResetInterval {
                accumDX = 0
                accumDY = 0
            }

            lastMoveTime = now
            accumDX += dx
            accumDY += dy

            let dist = hypot(accumDX, accumDY)
            if dist >= snap.gestureThreshold {
                let direction: GestureDirection
                if abs(accumDX) >= abs(accumDY) {
                    direction = accumDX < 0 ? .left : .right
                } else {
                    direction = accumDY < 0 ? .up : .down
                }

                // Suppress repeated triggers in the same direction from a single long swipe
                if gestureFired,
                   direction == lastFiredDirection,
                   (now - lastFiredTime) < sameDirectionCooldown {
                    accumDX = 0
                    accumDY = 0
                    return
                }

                gestureFired = true
                lastFiredDirection = direction
                lastFiredTime = now
                accumDX = 0
                accumDY = 0

                switch direction {
                case .left:
                    actionToFire = snap.naturalMouseScrolling
                        ? WindowNavigator.switchDesktopRight
                        : WindowNavigator.switchDesktopLeft
                case .right:
                    actionToFire = snap.naturalMouseScrolling
                        ? WindowNavigator.switchDesktopLeft
                        : WindowNavigator.switchDesktopRight
                case .up:
                    actionToFire = WindowNavigator.triggerMissionControl
                case .down:
                    actionToFire = WindowNavigator.triggerAppExpose
                }
            }
        }

        if let action = actionToFire {
            DispatchQueue.main.async {
                action()
            }
        }
    }

    private func onGestureButtonStateChanged(pressed: Bool) {
        let snap = RuntimeConfig.shared.snapshot
        guard snap.isMouseGestureEnabled else { return }

        if snap.topButtonAction != .gestures {
            var shouldFireCustom = false
            lock.withLock {
                if pressed {
                    if !isGestureHeld {
                        isGestureHeld = true
                        shouldFireCustom = true
                    }
                } else {
                    resetGestureStateLocked()
                }
            }
            if shouldFireCustom {
                let action = snap.topButtonAction
                Task { @MainActor in
                    WindowNavigator.performTopButtonAction(action)
                }
            }
            return
        }

        var fireClickMissionControl = false

        lock.withLock {
            if pressed {
                if !isGestureHeld {
                    resetGestureStateLocked()
                    isGestureHeld = true
                }
            } else {
                if isGestureHeld {
                    if !gestureFired {
                        fireClickMissionControl = true
                    }
                    resetGestureStateLocked()
                }
            }
        }

        if fireClickMissionControl {
            DispatchQueue.main.async {
                WindowNavigator.triggerMissionControl()
            }
        }
    }

    // MARK: - IOHIDDevice Lifecycle

    private func onDeviceConnected(_ device: IOHIDDevice) {
        let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String) ?? "Logitech Mouse"
        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) ?? ""
        let isBluetooth = transport.localizedCaseInsensitiveContains("bluetooth")
        let devCtx = DeviceContext(device: device, name: name, isBluetooth: isBluetooth)

        lock.withLock {
            activeDevices[device] = devCtx
        }

        logger.info("Connected HID device: \(name, privacy: .public) (transport: \(transport, privacy: .public))")

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(
            device,
            devCtx.reportBuffer,
            devCtx.reportBufferSize,
            { ctx, _, sender, _, _, report, reportLength in
                guard let ctx, let sender else { return }
                let handler = Unmanaged<LogitechPopHandler>.fromOpaque(ctx).takeUnretainedValue()
                let dev = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
                let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                handler.handleInputReport(device: dev, bytes: bytes)
            },
            selfPtr
        )

        // Probe HID++ 2.0 ReprogControlsV4 (0x1B04):
        // Bluetooth devices use deviceIndex 0xFF and long reports (0x11) directly.
        // USB Bolt/Unifying receivers use slots 0x01..0x06 (plus 0xFF for direct USB).
        if isBluetooth {
            sendFeatureLookup(device: device, deviceIndex: 0xFF, featureID: 0x1B04, longOnly: true)
        } else {
            sendFeatureLookup(device: device, deviceIndex: 0xFF, featureID: 0x1B04, longOnly: false)
            for slot: UInt8 in 1...6 {
                sendFeatureLookup(device: device, deviceIndex: slot, featureID: 0x1B04, longOnly: false)
            }
        }

        updateConnectedMouseStatus()
    }

    private func onDeviceRemoved(_ device: IOHIDDevice) {
        let removed = lock.withLock { () -> DeviceContext? in
            let ctx = activeDevices.removeValue(forKey: device)
            resetGestureStateLocked()
            return ctx
        }
        if let devCtx = removed {
            IOHIDDeviceRegisterInputReportCallback(device, devCtx.reportBuffer, 0, nil, nil)
            logger.info("Removed HID device: \(devCtx.name, privacy: .public)")
        }
        updateConnectedMouseStatus()
    }

    private func updateConnectedMouseStatus() {
        let name: String? = lock.withLock {
            activeDevices.values.first(where: { $0.reprogFeatureIndex != nil })?.name
                ?? activeDevices.values.first?.name
        }
        DispatchQueue.main.async {
            if AppState.shared.connectedMouseName != name {
                AppState.shared.connectedMouseName = name
            }
        }
    }

    // MARK: - HID++ 2.0 Protocol (ReprogControlsV4 / 0x1B04)

    @discardableResult
    private func sendShortReport(device: IOHIDDevice, deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, params: [UInt8]) -> IOReturn {
        var packet = [UInt8](repeating: 0, count: 7)
        packet[0] = reportIDShort
        packet[1] = deviceIndex
        packet[2] = featureIndex
        packet[3] = (functionID << 4) | (swID & 0x0F)
        for i in 0..<min(3, params.count) {
            packet[4 + i] = params[i]
        }
        return packet.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportIDShort), ptr, packet.count)
        }
    }

    @discardableResult
    private func sendLongReport(device: IOHIDDevice, deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, params: [UInt8]) -> IOReturn {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = reportIDLong
        packet[1] = deviceIndex
        packet[2] = featureIndex
        packet[3] = (functionID << 4) | (swID & 0x0F)
        for i in 0..<min(16, params.count) {
            packet[4 + i] = params[i]
        }
        return packet.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportIDLong), ptr, packet.count)
        }
    }

    private func sendFeatureLookup(device: IOHIDDevice, deviceIndex: UInt8, featureID: UInt16, longOnly: Bool) {
        let hi = UInt8((featureID >> 8) & 0xFF)
        let lo = UInt8(featureID & 0xFF)
        if !longOnly {
            sendShortReport(device: device, deviceIndex: deviceIndex, featureIndex: 0x00, functionID: 0x00, params: [hi, lo, 0x00])
        }
        let kr = sendLongReport(device: device, deviceIndex: deviceIndex, featureIndex: 0x00, functionID: 0x00, params: [hi, lo, 0x00])
        if kr != kIOReturnSuccess {
            logger.error("sendFeatureLookup(0x\(String(featureID, radix: 16), privacy: .public), dev=0x\(String(deviceIndex, radix: 16), privacy: .public)) failed: 0x\(String(kr, radix: 16), privacy: .public)")
        }
    }

    private func divertCID(device: IOHIDDevice, deviceIndex: UInt8, featureIndex: UInt8, cid: UInt16) {
        let hi = UInt8((cid >> 8) & 0xFF)
        let lo = UInt8(cid & 0xFF)
        // ReprogControlsV4 fn 3 = setCidReporting: [cidHi, cidLo, flags(bit0=divert, bit1=dvalid -> 0x03)]
        let kr = sendLongReport(device: device, deviceIndex: deviceIndex, featureIndex: featureIndex, functionID: 0x03, params: [hi, lo, 0x03, 0x00, 0x00])
        logger.info("Divert CID 0x\(String(cid, radix: 16), privacy: .public) -> 0x\(String(kr, radix: 16), privacy: .public)")
    }

    private func handleInputReport(device: IOHIDDevice, bytes: [UInt8]) {
        guard bytes.count >= 7 else { return }
        let reportID = bytes[0]
        guard reportID == reportIDShort || reportID == reportIDLong else { return }

        let devIdx = bytes[1]
        let featIdx = bytes[2]
        let fnAndSw = bytes[3]
        let fnID = (fnAndSw >> 4) & 0x0F
        let respSwID = fnAndSw & 0x0F

        guard let devCtx = lock.withLock({ activeDevices[device] }) else { return }

        // 1. Response to Root (0x00) getFeature(0x1B04)
        if featIdx == 0x00 && fnID == 0x00 && respSwID == swID {
            let foundFeatureIndex = bytes[4]
            if foundFeatureIndex != 0x00 {
                devCtx.deviceIndex = devIdx
                devCtx.reprogFeatureIndex = foundFeatureIndex
                devCtx.divertedCIDs.removeAll()
                logger.info("Found ReprogControlsV4 (0x1B04) on \(devCtx.name, privacy: .public) at featIdx=0x\(String(foundFeatureIndex, radix: 16), privacy: .public), devIdx=0x\(String(devIdx, radix: 16), privacy: .public)")
                // Query ReprogControlsV4 getCount (fn 0)
                sendLongReport(device: device, deviceIndex: devIdx, featureIndex: foundFeatureIndex, functionID: 0x00, params: [])
                updateConnectedMouseStatus()
            }
            return
        }

        // 2. Messages from ReprogControlsV4 feature
        guard let reprogIdx = devCtx.reprogFeatureIndex, featIdx == reprogIdx else { return }

        // Event: divertedButtonsEvent (fn 0, swID == 0 for unsolicited device notification)
        if fnID == 0x00 && respSwID == 0x00 {
            // Payload contains up to 4 active 16-bit CIDs (bytes 4..11); 0x0000 means released
            var pressedCIDs: Set<UInt16> = []
            var offset = 4
            while offset + 1 < min(bytes.count, 12) {
                let cid = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
                if cid != 0 {
                    pressedCIDs.insert(cid)
                }
                offset += 2
            }
            let isAnyGesturePressed = !pressedCIDs.isDisjoint(with: devCtx.divertedCIDs)
            onGestureButtonStateChanged(pressed: isAnyGesturePressed)
            return
        }

        // Response to getCount (fn 0, respSwID == swID)
        if fnID == 0x00 && respSwID == swID {
            let count = min(bytes[4], 16)
            devCtx.controlCount = count
            devCtx.nextControlIndexToQuery = 0
            logger.info("ReprogControlsV4 control count on \(devCtx.name, privacy: .public): \(count)")
            if count > 0 {
                devCtx.nextControlIndexToQuery = 1
                // Query getCidInfo(0) -> fn 1 sequentially so BLE GATT queue never drops packets
                sendLongReport(device: device, deviceIndex: devIdx, featureIndex: reprogIdx, functionID: 0x01, params: [0])
            }
            return
        }

        // Response to getCidInfo (fn 1, respSwID == swID)
        if fnID == 0x01 && respSwID == swID && bytes.count >= 10 {
            let cid = (UInt16(bytes[4]) << 8) | UInt16(bytes[5])
            let flags = bytes[8]
            let isVirtual = (flags & 0x80) != 0
            let isDivertable = (flags & 0x20) != 0
            logger.info("Control CID=0x\(String(cid, radix: 16), privacy: .public) flags=0x\(String(flags, radix: 16), privacy: .public) divertable=\(isDivertable) virtual=\(isVirtual)")

            // Collect non-L/R/M/Back/Forward physical divertable buttons (e.g. POP Mouse Top/Emoji button)
            if !excludedButtonCIDs.contains(cid) && !isVirtual && (preferredGestureCIDs.contains(cid) || isDivertable) {
                devCtx.divertedCIDs.insert(cid)
            }

            if devCtx.nextControlIndexToQuery < devCtx.controlCount {
                let nextIdx = devCtx.nextControlIndexToQuery
                devCtx.nextControlIndexToQuery += 1
                sendLongReport(device: device, deviceIndex: devIdx, featureIndex: reprogIdx, functionID: 0x01, params: [nextIdx])
            } else {
                // Finished enumerating all controls — now divert the discovered Top/Gesture CID(s)
                for targetCID in devCtx.divertedCIDs.sorted() {
                    divertCID(device: device, deviceIndex: devIdx, featureIndex: reprogIdx, cid: targetCID)
                }
            }
        }
    }
}
