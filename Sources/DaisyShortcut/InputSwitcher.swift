import Foundation
import Carbon
import CoreGraphics
import IOKit
import IOKit.hidsystem

/// Zero-delay keyboard input source switcher triggered by a configurable key.
final class InputSwitcher: @unchecked Sendable {
    static let shared = InputSwitcher()

    private struct InputSourceInfo {
        let id: String
        let name: String
    }

    private let lock = NSLock()
    private var pendingKey: InputSwitchKey?
    private var pendingDownTime: TimeInterval = 0
    private var lastProgrammaticCapsResetTime: TimeInterval = 0
    private var consumedFunctionKeyCode: Int?

    // Hardware modifier masks (IOKit/hidsystem/IOLLEvent.h)
    private let leftCtrlMask: UInt64 = 0x00000001  // NX_DEVICELCTLKEYMASK
    private let rightCtrlMask: UInt64 = 0x00002000 // NX_DEVICERCTLKEYMASK
    private let leftCmdMask: UInt64 = 0x00000008   // NX_DEVICELCMDKEYMASK
    private let rightCmdMask: UInt64 = 0x00000010  // NX_DEVICERCMDKEYMASK
    private let leftAltMask: UInt64 = 0x00000020   // NX_DEVICELALTKEYMASK
    private let rightAltMask: UInt64 = 0x00000040  // NX_DEVICERALTKEYMASK

    private let capsLockQueue = DispatchQueue(label: "com.heonsang.DaisyShortcut.capsLock", qos: .userInteractive)

    // Cached enabled TISInputSource list (accessed only on MainActor / main thread)
    private var cachedInputSources: [InputSourceInfo] = []

    private init() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshInputSources()
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshInputSources()
            }
        }
    }

    /// Called on every CGEvent in the event tap. Must stay ultra-fast and non-blocking.
    /// Returns `true` when the event should be consumed (e.g., a bound function key).
    @discardableResult
    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        let snap = RuntimeConfig.shared.snapshot
        guard snap.isInputSwitchEnabled else {
            cancelPending()
            return false
        }

        let targetKey = snap.inputSwitchKey

        if targetKey.isFunctionKey {
            cancelPending()
            return handleFunctionKeyEvent(type: type, event: event, targetKey: targetKey)
        }

        if targetKey.isCapsLock {
            cancelPending()
            handleCapsLockEvent(type: type, event: event)
            return false
        }

        handleSoloModifierEvent(type: type, event: event, targetKey: targetKey)
        return false
    }

    private func handleSoloModifierEvent(type: CGEventType, event: CGEvent, targetKey: InputSwitchKey) {
        switch type {
        case .flagsChanged:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let rawFlags = event.flags.rawValue

            if keyCode == targetKey.keyCode {
                let isTargetDown = isModifierPressed(targetKey, rawFlags: rawFlags)
                let hasOtherMods = hasOtherModifiers(for: targetKey, flags: event.flags, rawFlags: rawFlags)

                if isTargetDown && !hasOtherMods {
                    lock.withLock {
                        pendingKey = targetKey
                        pendingDownTime = ProcessInfo.processInfo.systemUptime
                    }
                } else if !isTargetDown {
                    let shouldSwitch: Bool = lock.withLock {
                        defer { pendingKey = nil }
                        guard pendingKey == targetKey && !hasOtherMods else { return false }
                        let elapsed = ProcessInfo.processInfo.systemUptime - pendingDownTime
                        return elapsed < 0.35
                    }
                    if shouldSwitch {
                        DispatchQueue.main.async { [weak self] in
                            self?.switchToNextInputSource()
                        }
                    }
                } else {
                    cancelPending()
                }
            } else {
                // Any other modifier key pressed/released cancels solo modifier tap
                cancelPending()
            }

        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            cancelPending()

        default:
            break
        }
    }

    private func handleCapsLockEvent(type: CGEventType, event: CGEvent) {
        guard type == .flagsChanged else { return }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == kVK_CapsLock else { return }

        let otherMods: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
        guard event.flags.intersection(otherMods).isEmpty else { return }

        let isAlphaShiftOn = event.flags.contains(.maskAlphaShift)
        let now = ProcessInfo.processInfo.systemUptime

        let isResetEcho: Bool = lock.withLock {
            !isAlphaShiftOn && (now - lastProgrammaticCapsResetTime) < 0.25
        }
        guard !isResetEcho else { return }

        if isAlphaShiftOn {
            lock.withLock {
                lastProgrammaticCapsResetTime = now
            }
            resetCapsLockOff()
        }

        DispatchQueue.main.async { [weak self] in
            self?.switchToNextInputSource()
        }
    }

    private func handleFunctionKeyEvent(type: CGEventType, event: CGEvent, targetKey: InputSwitchKey) -> Bool {
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == targetKey.keyCode else { return false }

        switch type {
        case .keyDown:
            // macOS sets .maskSecondaryFn on function keys, so only reject Command/Shift/Control/Option.
            let disallowedMods: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
            guard event.flags.intersection(disallowedMods).isEmpty else { return false }

            let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !isAutoRepeat {
                lock.withLock {
                    consumedFunctionKeyCode = keyCode
                }
                DispatchQueue.main.async { [weak self] in
                    self?.switchToNextInputSource()
                }
            }
            return true

        case .keyUp:
            return lock.withLock {
                if consumedFunctionKeyCode == keyCode {
                    consumedFunctionKeyCode = nil
                    return true
                }
                return false
            }

        default:
            return false
        }
    }

    private func isModifierPressed(_ key: InputSwitchKey, rawFlags: UInt64) -> Bool {
        switch key {
        case .rightCommand: return (rawFlags & rightCmdMask) != 0
        case .leftCommand:  return (rawFlags & leftCmdMask) != 0
        case .rightOption:  return (rawFlags & rightAltMask) != 0
        case .leftOption:   return (rawFlags & leftAltMask) != 0
        case .leftControl:  return (rawFlags & leftCtrlMask) != 0
        case .leftFn:       return (rawFlags & CGEventFlags.maskSecondaryFn.rawValue) != 0
        default:            return false
        }
    }

    private func hasOtherModifiers(for key: InputSwitchKey, flags: CGEventFlags, rawFlags: UInt64) -> Bool {
        switch key {
        case .rightCommand:
            let otherFlags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
            return (rawFlags & leftCmdMask) != 0 || !flags.intersection(otherFlags).isEmpty
        case .leftCommand:
            let otherFlags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
            return (rawFlags & rightCmdMask) != 0 || !flags.intersection(otherFlags).isEmpty
        case .rightOption:
            let otherFlags: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskSecondaryFn]
            return (rawFlags & leftAltMask) != 0 || !flags.intersection(otherFlags).isEmpty
        case .leftOption:
            let otherFlags: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskSecondaryFn]
            return (rawFlags & rightAltMask) != 0 || !flags.intersection(otherFlags).isEmpty
        case .leftControl:
            let otherFlags: CGEventFlags = [.maskCommand, .maskShift, .maskAlternate, .maskSecondaryFn]
            return (rawFlags & rightCtrlMask) != 0 || !flags.intersection(otherFlags).isEmpty
        case .leftFn:
            let otherFlags: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
            return !flags.intersection(otherFlags).isEmpty
        default:
            return false
        }
    }

    private func resetCapsLockOff() {
        capsLockQueue.async {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
            guard service != IO_OBJECT_NULL else { return }
            defer { IOObjectRelease(service) }

            var connect: io_connect_t = 0
            let openResult = IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect)
            guard openResult == KERN_SUCCESS else { return }
            defer { IOServiceClose(connect) }

            _ = IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), false)
        }
    }

    private func cancelPending() {
        lock.withLock {
            pendingKey = nil
        }
    }

    @MainActor
    func refreshInputSourcesNow() {
        loadInputSources()
    }

    @MainActor
    func switchToNextInputSourceNow() {
        switchToNextInputSource()
    }

    private func refreshInputSources() {
        loadInputSources()
    }

    @discardableResult
    private func loadInputSources() -> [String] {
        let filter = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsSelectCapable: true,
            kTISPropertyInputSourceIsEnabled: true
        ] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return cachedInputSources.map(\.name)
        }

        let allowedTypes: Set<String> = [
            kTISTypeKeyboardLayout as String,
            kTISTypeKeyboardInputMode as String,
            kTISTypeKeyboardInputMethodWithoutModes as String
        ]

        var seenIDs: Set<String> = []
        var sources: [InputSourceInfo] = []

        for source in list {
            guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
            let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
            guard !seenIDs.contains(id) else { continue }

            if let typePtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) {
                let sourceType = Unmanaged<CFString>.fromOpaque(typePtr).takeUnretainedValue() as String
                guard allowedTypes.contains(sourceType) else { continue }
            }

            let name: String
            if let namePtr = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) {
                name = Unmanaged<CFString>.fromOpaque(namePtr).takeUnretainedValue() as String
            } else {
                name = id
            }

            seenIDs.insert(id)
            sources.append(InputSourceInfo(id: id, name: name))
        }

        cachedInputSources = sources
        return sources.map(\.name)
    }

    private func switchToNextInputSource() {
        if cachedInputSources.count < 2 {
            refreshInputSources()
        }
        guard cachedInputSources.count >= 2 else { return }

        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let currentID: String
        if let ptr = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) {
            currentID = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
        } else {
            currentID = ""
        }

        let currentIndex = cachedInputSources.firstIndex(where: { $0.id == currentID })
        let nextIndex = currentIndex.map { ($0 + 1) % cachedInputSources.count } ?? 0
        selectInputSource(byID: cachedInputSources[nextIndex].id)
    }

    private func selectInputSource(byID id: String) {
        let filter = [kTISPropertyInputSourceID: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let target = list.first else {
            return
        }
        TISSelectInputSource(target)
    }
}
