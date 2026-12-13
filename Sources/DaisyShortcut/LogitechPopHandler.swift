import Foundation
import IOKit
import IOKit.hid
import CoreGraphics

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

    private let lock = NSLock()
    private var manager: IOHIDManager?
    private var activeDevices: [IOHIDDevice: DeviceContext] = [:]

    // Gesture tracking state (read/written from HID callback & CGEventTap)
    private var isGestureHeld = false
    private var gestureFired = false
    private var accumDX: Double = 0
    private var accumDY: Double = 0

    private let logitechVendorID = 0x046D
    private let reportIDShort: UInt8 = 0x10 // 7 bytes
    private let reportIDLong: UInt8 = 0x11  // 20 bytes
    private let swID: UInt8 = 0x0D          // Software ID nibble for our HID++ queries

    // Known Logitech Top/Gesture/Emoji button Control IDs (CIDs)
    // 0x00C3 = Gesture button, 0x00D7 = Smart Shift / Top button, 0x00FD = Emoji/Top (POP Mouse),
    // 0x0190 = Emoji/Top (POP Mouse variant), 0x00C4 = Gesture 2, 0x0056 = Back, 0x0053 = Forward
    private let preferredGestureCIDs: Set<UInt16> = [0x00C3, 0x00D7, 0x00FD, 0x0190, 0x00C4]
    private let standardButtonCIDs: Set<UInt16> = [0x0050, 0x0051, 0x0052] // Left, Right, Middle

    private final class DeviceContext {
        let device: IOHIDDevice
        let name: String
        var deviceIndex: UInt8 = 0xFF
        var reprogFeatureIndex: UInt8?
        var divertedCIDs: Set<UInt16> = []
        var reportBuffer = [UInt8](repeating: 0, count: 64)
        var controlCount: UInt8 = 0

        init(device: IOHIDDevice, name: String) {
            self.device = device
            self.name = name
        }
    }

    private init() {}

    func start() {
        stop()

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // Match Logitech vendor-specific HID++ interfaces (0xFF43 for Bluetooth/Bolt, 0xFF00 for Unifying)
        let matching: [[String: Any]] = [
            [kIOHIDVendorIDKey: logitechVendorID, kIOHIDPrimaryUsagePageKey: 0xFF43],
            [kIOHIDVendorIDKey: logitechVendorID, kIOHIDPrimaryUsagePageKey: 0xFF00]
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

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = mgr
    }

    func stop() {
        if let mgr = manager {
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        lock.withLock {
            activeDevices.removeAll()
            isGestureHeld = false
            gestureFired = false
        }
        updateConnectedMouseStatus()
    }

    /// Called by EventTapManager on mouse movement events to track gesture direction while button is held.
    func handleMouseMove(dx: Double, dy: Double) {
        let snap = RuntimeConfig.shared.snapshot
        guard snap.isMouseGestureEnabled, snap.topButtonAction == .gestures else { return }

        var actionToFire: (() -> Void)?

        lock.withLock {
            guard isGestureHeld, !gestureFired else { return }
            accumDX += dx
            accumDY += dy

            let dist = hypot(accumDX, accumDY)
            if dist >= snap.gestureThreshold {
                gestureFired = true
                if abs(accumDX) >= abs(accumDY) {
                    // Horizontal drag -> Switch between desktops (follows Natural Mouse Scrolling setting)
                    let moveLeft = accumDX < 0
                    let goRight = snap.naturalMouseScrolling ? moveLeft : !moveLeft
                    actionToFire = goRight ? WindowNavigator.switchDesktopRight : WindowNavigator.switchDesktopLeft
                } else {
                    // Vertical drag -> Up = Mission Control, Down = App Exposé
                    if accumDY < 0 {
                        actionToFire = WindowNavigator.triggerMissionControl
                    } else {
                        actionToFire = WindowNavigator.triggerAppExpose
                    }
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
                    isGestureHeld = false
                    gestureFired = false
                    accumDX = 0
                    accumDY = 0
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
                    isGestureHeld = true
                    gestureFired = false
                    accumDX = 0
                    accumDY = 0
                }
            } else {
                if isGestureHeld {
                    if !gestureFired {
                        fireClickMissionControl = true
                    }
                    isGestureHeld = false
                    gestureFired = false
                    accumDX = 0
                    accumDY = 0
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
        let devCtx = DeviceContext(device: device, name: name)

        lock.withLock {
            activeDevices[device] = devCtx
        }

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        devCtx.reportBuffer.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            IOHIDDeviceRegisterInputReportCallback(
                device,
                base,
                buf.count,
                { ctx, _, sender, _, _, report, reportLength in
                    guard let ctx, let sender else { return }
                    let handler = Unmanaged<LogitechPopHandler>.fromOpaque(ctx).takeUnretainedValue()
                    let dev = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
                    let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                    handler.handleInputReport(device: dev, bytes: bytes)
                },
                selfPtr
            )
        }

        // Probe HID++ 2.0 ReprogControlsV4 (0x1B04):
        // 0xFF for Bluetooth direct connection (POP Mouse BLE), plus 0x01..0x06 for Bolt/Unifying receiver slots
        sendFeatureLookup(device: device, deviceIndex: 0xFF, featureID: 0x1B04)
        for slot: UInt8 in 1...6 {
            sendFeatureLookup(device: device, deviceIndex: slot, featureID: 0x1B04)
        }

        updateConnectedMouseStatus()
    }

    private func onDeviceRemoved(_ device: IOHIDDevice) {
        lock.withLock {
            activeDevices.removeValue(forKey: device)
            isGestureHeld = false
            gestureFired = false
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

    private func sendShortReport(device: IOHIDDevice, deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, params: [UInt8]) {
        var packet = [UInt8](repeating: 0, count: 7)
        packet[0] = reportIDShort
        packet[1] = deviceIndex
        packet[2] = featureIndex
        packet[3] = (functionID << 4) | (swID & 0x0F)
        for i in 0..<min(3, params.count) {
            packet[4 + i] = params[i]
        }
        packet.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            _ = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportIDShort), ptr, packet.count)
        }
    }

    private func sendLongReport(device: IOHIDDevice, deviceIndex: UInt8, featureIndex: UInt8, functionID: UInt8, params: [UInt8]) {
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = reportIDLong
        packet[1] = deviceIndex
        packet[2] = featureIndex
        packet[3] = (functionID << 4) | (swID & 0x0F)
        for i in 0..<min(16, params.count) {
            packet[4 + i] = params[i]
        }
        packet.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            _ = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportIDLong), ptr, packet.count)
        }
    }

    private func sendFeatureLookup(device: IOHIDDevice, deviceIndex: UInt8, featureID: UInt16) {
        let hi = UInt8((featureID >> 8) & 0xFF)
        let lo = UInt8(featureID & 0xFF)
        sendShortReport(device: device, deviceIndex: deviceIndex, featureIndex: 0x00, functionID: 0x00, params: [hi, lo, 0x00])
        sendLongReport(device: device, deviceIndex: deviceIndex, featureIndex: 0x00, functionID: 0x00, params: [hi, lo, 0x00])
    }

    private func divertCID(device: IOHIDDevice, deviceIndex: UInt8, featureIndex: UInt8, cid: UInt16) {
        let hi = UInt8((cid >> 8) & 0xFF)
        let lo = UInt8(cid & 0xFF)
        // ReprogControlsV4 fn 3 = setCidReporting: [cidHi, cidLo, flags(bit0=divert, bit1=dvalid -> 0x03)]
        sendLongReport(device: device, deviceIndex: deviceIndex, featureIndex: featureIndex, functionID: 0x03, params: [hi, lo, 0x03, 0x00, 0x00])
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
            let count = bytes[4]
            devCtx.controlCount = count
            for i in 0..<min(count, 16) {
                // Query getCidInfo(index) -> fn 1
                sendLongReport(device: device, deviceIndex: devIdx, featureIndex: reprogIdx, functionID: 0x01, params: [i])
            }
            return
        }

        // Response to getCidInfo (fn 1, respSwID == swID)
        if fnID == 0x01 && respSwID == swID && bytes.count >= 10 {
            let cid = (UInt16(bytes[4]) << 8) | UInt16(bytes[5])
            let flags = bytes[8]
            let isDivertable = (flags & 0x10) != 0 || (flags & 0x20) != 0
            // Divert if it's a known POP Mouse top/gesture CID, or any non-L/R/M divertable gesture button
            if !standardButtonCIDs.contains(cid) && (preferredGestureCIDs.contains(cid) || isDivertable) {
                if preferredGestureCIDs.contains(cid) || devCtx.divertedCIDs.isEmpty {
                    devCtx.divertedCIDs.insert(cid)
                    divertCID(device: device, deviceIndex: devIdx, featureIndex: reprogIdx, cid: cid)
                }
            }
        }
    }
}
