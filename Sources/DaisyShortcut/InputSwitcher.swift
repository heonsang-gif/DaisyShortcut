import Foundation
import Carbon
import CoreGraphics

/// Zero-delay English <-> Korean input source switcher triggered by solo-tapping Right Command.
final class InputSwitcher: @unchecked Sendable {
    static let shared = InputSwitcher()

    private let lock = NSLock()
    private var rightCmdPending = false
    private var rightCmdDownTime: TimeInterval = 0

    // Hardware modifier masks (IOKit / NSEvent)
    private let leftCmdMask: UInt64 = 0x00000008  // NX_DEVICELCMDKEYMASK
    private let rightCmdMask: UInt64 = 0x00000010 // NX_DEVICERCMDKEYMASK
    private let otherModMasks: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]

    // Cached TISInputSource references (accessed only on MainActor / main thread)
    private var cachedEnglishID: String?
    private var cachedKoreanID: String?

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
    func handleEvent(type: CGEventType, event: CGEvent) {
        guard RuntimeConfig.shared.snapshot.isInputSwitchEnabled else {
            cancelPending()
            return
        }

        switch type {
        case .flagsChanged:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let rawFlags = event.flags.rawValue
            let isLeftCmdDown = (rawFlags & leftCmdMask) != 0
            let isRightCmdDown = (rawFlags & rightCmdMask) != 0
            let hasOtherMods = !event.flags.intersection(otherModMasks).isEmpty

            if keyCode == kVK_RightCommand {
                if isRightCmdDown && !isLeftCmdDown && !hasOtherMods {
                    lock.withLock {
                        rightCmdPending = true
                        rightCmdDownTime = ProcessInfo.processInfo.systemUptime
                    }
                } else if !isRightCmdDown {
                    let shouldSwitch: Bool = lock.withLock {
                        defer { rightCmdPending = false }
                        guard rightCmdPending && !isLeftCmdDown && !hasOtherMods else { return false }
                        let elapsed = ProcessInfo.processInfo.systemUptime - rightCmdDownTime
                        return elapsed < 0.35
                    }
                    if shouldSwitch {
                        DispatchQueue.main.async { [weak self] in
                            self?.toggleEnglishKorean()
                        }
                    }
                } else {
                    cancelPending()
                }
            } else {
                // Any other modifier key pressed/released cancels solo Right Command
                cancelPending()
            }

        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            cancelPending()

        default:
            break
        }
    }

    private func cancelPending() {
        lock.withLock {
            rightCmdPending = false
        }
    }

    private func refreshInputSources() {
        let filter = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else {
            return
        }

        var engFallback: String?
        var engPreferred: String?
        var korPreferred: String?

        for source in list {
            guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
            let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String

            guard let selectablePtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsSelectCapable) else { continue }
            let isSelectable = Unmanaged<CFBoolean>.fromOpaque(selectablePtr).takeUnretainedValue() == kCFBooleanTrue
            guard isSelectable else { continue }

            if id == "com.apple.keylayout.ABC" || id == "com.apple.keylayout.US" {
                engPreferred = engPreferred ?? id
            } else if id.hasPrefix("com.apple.keylayout.") && engFallback == nil {
                engFallback = id
            }

            if id.contains("Korean") {
                if id.contains("2SetKorean") {
                    korPreferred = id
                } else if korPreferred == nil {
                    korPreferred = id
                }
            }
        }

        cachedEnglishID = engPreferred ?? engFallback
        cachedKoreanID = korPreferred
    }

    private func toggleEnglishKorean() {
        if cachedEnglishID == nil || cachedKoreanID == nil {
            refreshInputSources()
        }
        guard let engID = cachedEnglishID, let korID = cachedKoreanID else { return }

        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let currentID: String
        if let ptr = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) {
            currentID = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
        } else {
            currentID = ""
        }

        let targetID = currentID.contains("Korean") ? engID : korID
        selectInputSource(byID: targetID)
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
