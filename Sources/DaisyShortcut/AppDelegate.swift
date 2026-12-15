import AppKit
import ApplicationServices
import IOKit.hid

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var popoverController: MenuPopoverViewController!
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure background menu-bar agent (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()

        // Start core engines
        _ = InputSwitcher.shared
        _ = WindowsShortcutHandler.shared
        _ = RedDotQuitter.shared
        _ = GreenDotMaximizer.shared
        startEngines()

        // Poll gently every 2s until both permissions are granted, then stop polling to keep 0% idle CPU
        startPermissionPollingIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        permissionTimer = nil
        EventTapManager.shared.stop()
        LogitechPopHandler.shared.stop()
    }

    // MARK: - Status Item & Pure AppKit NSPopover

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            if let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
               let img = NSImage(contentsOf: url) {
                img.size = NSSize(width: 18, height: 18)
                img.isTemplate = false // Keep blue daisy color
                button.image = img
            } else {
                button.image = NSImage(systemSymbolName: "command.circle.fill", accessibilityDescription: "Daisy Shortcut")
            }
            button.toolTip = "Daisy Shortcut"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        popoverController = MenuPopoverViewController(
            onGrantAccessibility: { [weak self] in
                self?.closePopover()
                AppState.shared.requestAccessibilityPermission()
            },
            onGrantInputMonitoring: { [weak self] in
                self?.closePopover()
                AppState.shared.requestInputMonitoringPermission()
            },
            onRefreshPermissions: { [weak self] in
                guard let self else { return }
                AppState.shared.refreshPermissions()
                self.startEngines()
                self.startPermissionPollingIfNeeded()
                self.popoverController.reloadContent()
                self.popover.contentSize = self.popoverController.preferredContentSize
            },
            onRelaunch: { [weak self] in
                self?.closePopover()
                AppState.shared.relaunchApp()
            },
            onReconnect: { [weak self] in
                guard let self else { return }
                self.startEngines()
                self.startPermissionPollingIfNeeded()
                self.popoverController.reloadContent()
                self.popover.contentSize = self.popoverController.preferredContentSize
            },
            onQuit: { [weak self] in
                self?.closePopover()
                NSApp.terminate(nil)
            },
            onSizeChanged: { [weak self] newSize in
                self?.popover.contentSize = newSize
            }
        )

        popover = NSPopover()
        popover.contentViewController = popoverController
        popover.behavior = .transient
        popover.animates = true
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }

        AppState.shared.refreshPermissions()
        RuntimeConfig.shared.refreshSystemNaturalScrolling()
        InputSwitcher.shared.refreshInputSourcesNow()
        popoverController.reloadContent()
        popover.contentSize = popoverController.preferredContentSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    // MARK: - Engine Management

    private func startPermissionPollingIfNeeded() {
        guard permissionTimer == nil else { return }
        guard !AppState.shared.hasAccessibilityPermission || !AppState.shared.hasInputMonitoringPermission else { return }

        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                AppState.shared.refreshPermissions()
                if AppState.shared.hasAccessibilityPermission && !EventTapManager.shared.isRunning {
                    _ = EventTapManager.shared.start()
                }
                if AppState.shared.hasAccessibilityPermission && AppState.shared.hasInputMonitoringPermission {
                    LogitechPopHandler.shared.start()
                    self.permissionTimer?.invalidate()
                    self.permissionTimer = nil
                }
            }
        }
    }

    private func startEngines() {
        AppState.shared.refreshPermissions()
        _ = EventTapManager.shared.start()
        LogitechPopHandler.shared.start()
    }
}

// MARK: - Pure AppKit Popover View Controller

@MainActor
private final class MenuPopoverViewController: NSViewController {
    private static let popoverWidth: CGFloat = 350

    private let onGrantAccessibility: @MainActor () -> Void
    private let onGrantInputMonitoring: @MainActor () -> Void
    private let onRefreshPermissions: @MainActor () -> Void
    private let onRelaunch: @MainActor () -> Void
    private let onReconnect: @MainActor () -> Void
    private let onQuit: @MainActor () -> Void
    private let onSizeChanged: @MainActor (NSSize) -> Void

    private let stackView = NSStackView()

    init(
        onGrantAccessibility: @escaping @MainActor () -> Void,
        onGrantInputMonitoring: @escaping @MainActor () -> Void,
        onRefreshPermissions: @escaping @MainActor () -> Void,
        onRelaunch: @escaping @MainActor () -> Void,
        onReconnect: @escaping @MainActor () -> Void,
        onQuit: @escaping @MainActor () -> Void,
        onSizeChanged: @escaping @MainActor (NSSize) -> Void
    ) {
        self.onGrantAccessibility = onGrantAccessibility
        self.onGrantInputMonitoring = onGrantInputMonitoring
        self.onRefreshPermissions = onRefreshPermissions
        self.onRelaunch = onRelaunch
        self.onReconnect = onReconnect
        self.onQuit = onQuit
        self.onSizeChanged = onSizeChanged
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.popoverWidth, height: 100))
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 0
        stackView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            stackView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            stackView.widthAnchor.constraint(equalToConstant: Self.popoverWidth)
        ])

        self.view = root
        reloadContent()
    }

    func reloadContent() {
        guard isViewLoaded else { return }

        for arranged in stackView.arrangedSubviews {
            stackView.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }

        let state = AppState.shared
        let allGranted = state.hasAccessibilityPermission && state.hasInputMonitoringPermission

        // Header status
        let statusTitle = allGranted
            ? "Daisy Shortcut  ●  Active"
            : "Daisy Shortcut  ●  Setup Needed"
        addRow(makeHeaderRow(title: statusTitle))
        addSeparator()

        // Permissions section (auto-hides once both are granted)
        if !allGranted {
            if state.hasAccessibilityPermission {
                addRow(makeStaticInfoRow(title: "✓ Accessibility: Granted"))
            } else {
                addRow(ActionRowView(
                    title: "Grant Accessibility…",
                    symbolName: "exclamationmark.triangle.fill",
                    onClick: onGrantAccessibility
                ))
            }

            if state.hasInputMonitoringPermission {
                addRow(makeStaticInfoRow(title: "✓ Input Monitoring: Granted"))
            } else {
                addRow(ActionRowView(
                    title: "Grant Input Monitoring…",
                    symbolName: "exclamationmark.triangle.fill",
                    onClick: onGrantInputMonitoring
                ))
            }

            addRow(ActionRowView(title: "Refresh Permissions", onClick: onRefreshPermissions))
            addRow(ActionRowView(title: "Relaunch App (apply new permissions)", onClick: onRelaunch))
            addSeparator()
        }

        // Feature 1: Configurable Key (native inline dropdown) -> Switch Language
        addRow(InputSwitchRowView(
            selectedKey: state.inputSwitchKey,
            isOn: state.isInputSwitchEnabled,
            onKeyChange: { newKey in
                AppState.shared.inputSwitchKey = newKey
            },
            onToggle: { isOn in
                AppState.shared.isInputSwitchEnabled = isOn
            }
        ))

        // Feature 1b: Control + C / V / X / Shift+V -> Copy & Paste
        addRow(ToggleRowView(
            title: "Ctrl + C / V / X / ⇧V → Copy & Paste",
            isOn: state.isWindowsCopyPasteEnabled
        ) { isOn in
            AppState.shared.isWindowsCopyPasteEnabled = isOn
        })

        // Feature 2: Red Close Button -> Quit Instance
        addRow(ToggleRowView(
            title: "Red Close Button → Quit Instance",
            isOn: state.isRedDotQuitEnabled
        ) { isOn in
            AppState.shared.isRedDotQuitEnabled = isOn
        })

        // Feature 2b: Green Button -> Maximize Window
        addRow(ToggleRowView(
            title: "Green Button → Maximize Window",
            isOn: state.isGreenDotMaximizeEnabled
        ) { isOn in
            AppState.shared.isGreenDotMaximizeEnabled = isOn
        })

        addSeparator()

        // Feature 3: Top Button -> Gestures (default) or custom action
        addRow(MouseButtonRowView(
            labelText: "Top Button →",
            options: TopButtonAction.allCases.map { ($0.rawValue, $0.displayName) },
            selectedRawValue: state.topButtonAction.rawValue,
            isOn: state.isMouseGestureEnabled,
            onActionChange: { raw in
                if let action = TopButtonAction(rawValue: raw) {
                    AppState.shared.topButtonAction = action
                }
            },
            onToggle: { isOn in
                AppState.shared.isMouseGestureEnabled = isOn
            }
        ))

        // Feature 4: SmartWheel Button -> Back (default) or custom action
        addRow(MouseButtonRowView(
            labelText: "SmartWheel Button →",
            options: SmartWheelAction.allCases.map { ($0.rawValue, $0.displayName) },
            selectedRawValue: state.smartWheelAction.rawValue,
            isOn: state.isSmartWheelActionEnabled,
            onActionChange: { raw in
                if let action = SmartWheelAction(rawValue: raw) {
                    AppState.shared.smartWheelAction = action
                }
            },
            onToggle: { isOn in
                AppState.shared.isSmartWheelActionEnabled = isOn
            }
        ))

        // Feature 4b: Mouse Side Buttons -> Back / Forward
        addRow(ToggleRowView(
            title: "Mouse Side Buttons → Back / Forward",
            isOn: state.isMouseSideButtonsEnabled
        ) { isOn in
            AppState.shared.isMouseSideButtonsEnabled = isOn
        })

        // Feature 5: Natural Mouse Scrolling (also controls desktop swipe direction)
        addRow(ToggleRowView(
            title: "Natural Mouse Scrolling",
            isOn: state.naturalMouseScrolling
        ) { isOn in
            AppState.shared.naturalMouseScrolling = isOn
        })

        addSeparator()

        // Launch at Login
        var loginRowRef: ToggleRowView?
        let loginRow = ToggleRowView(
            title: "Launch at Login",
            isOn: state.launchAtLogin
        ) { isOn in
            AppState.shared.setLaunchAtLogin(isOn)
            loginRowRef?.setOn(AppState.shared.launchAtLogin)
        }
        loginRowRef = loginRow
        addRow(loginRow)

        // Reconnect
        addRow(ActionRowView(title: "Reconnect Mouse & Shortcuts", onClick: onReconnect))

        addSeparator()

        // Quit
        addRow(ActionRowView(title: "Quit Daisy Shortcut", shortcutHint: "⌘Q", onClick: onQuit))

        updatePreferredSize(notify: false)
    }

    private func addRow(_ row: NSView) {
        row.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(row)
        row.widthAnchor.constraint(equalToConstant: Self.popoverWidth).isActive = true
    }

    private func addSeparator() {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(line)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 9),
            line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            line.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        addRow(container)
    }

    private func makeHeaderRow(title: String) -> NSView {
        let container = NSView()
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func makeStaticInfoRow(title: String) -> NSView {
        let container = NSView()
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -14),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func updatePreferredSize(notify: Bool = true) {
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        let size = NSSize(width: Self.popoverWidth, height: max(40, fitting.height))
        preferredContentSize = size
        if notify {
            onSizeChanged(size)
        }
    }
}

// MARK: - Native Popover Row Views

@MainActor
private final class PillToggleView: NSView {
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            updateAppearance(animated: true)
        }
    }

    private let trackLayer = CALayer()
    private let knobLayer = CALayer()

    private let trackWidth: CGFloat = 32
    private let trackHeight: CGFloat = 18
    private let knobPadding: CGFloat = 2

    init(isOn: Bool) {
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 18))
        wantsLayer = true
        layer?.masksToBounds = false

        trackLayer.cornerRadius = trackHeight / 2
        trackLayer.frame = CGRect(x: 0, y: 0, width: trackWidth, height: trackHeight)
        layer?.addSublayer(trackLayer)

        let knobSize = trackHeight - knobPadding * 2
        knobLayer.cornerRadius = knobSize / 2
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.shadowColor = NSColor.black.cgColor
        knobLayer.shadowOpacity = 0.22
        knobLayer.shadowRadius = 1.5
        knobLayer.shadowOffset = CGSize(width: 0, height: -0.5)
        layer?.addSublayer(knobLayer)

        updateAppearance(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: trackWidth, height: trackHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance(animated: false)
    }

    private func updateAppearance(animated: Bool) {
        let knobSize = trackHeight - knobPadding * 2
        let knobX = isOn ? (trackWidth - knobSize - knobPadding) : knobPadding
        let knobFrame = CGRect(x: knobX, y: knobPadding, width: knobSize, height: knobSize)

        var bgColor: CGColor = NSColor.controlAccentColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isOn {
                bgColor = NSColor.controlAccentColor.cgColor
            } else {
                bgColor = NSColor.labelColor.withAlphaComponent(0.22).cgColor
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.14)
        trackLayer.backgroundColor = bgColor
        knobLayer.frame = knobFrame
        CATransaction.commit()
    }
}

@MainActor
private class HoverRowView: NSView {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 2), xRadius: 5, yRadius: 5)
            bg.fill()
        }
        super.draw(dirtyRect)
    }
}

@MainActor
private final class ToggleRowView: HoverRowView {
    private let toggleSwitch: PillToggleView
    private let onToggle: @MainActor (Bool) -> Void

    init(title: String, isOn: Bool, onToggle: @escaping @MainActor (Bool) -> Void) {
        self.toggleSwitch = PillToggleView(isOn: isOn)
        self.onToggle = onToggle
        super.init(frame: .zero)

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggleSwitch.leadingAnchor, constant: -10),

            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleSwitch.widthAnchor.constraint(equalToConstant: 32),
            toggleSwitch.heightAnchor.constraint(equalToConstant: 18)
        ])
    }

    func setOn(_ isOn: Bool) {
        toggleSwitch.isOn = isOn
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            toggleSwitch.isOn.toggle()
            onToggle(toggleSwitch.isOn)
        }
    }
}

@MainActor
private final class InputSwitchRowView: HoverRowView {
    private let keyPopUp: NSPopUpButton
    private let toggleSwitch: PillToggleView
    private let onKeyChange: @MainActor (InputSwitchKey) -> Void
    private let onToggle: @MainActor (Bool) -> Void

    init(
        selectedKey: InputSwitchKey,
        isOn: Bool,
        onKeyChange: @escaping @MainActor (InputSwitchKey) -> Void,
        onToggle: @escaping @MainActor (Bool) -> Void
    ) {
        self.keyPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.toggleSwitch = PillToggleView(isOn: isOn)
        self.onKeyChange = onKeyChange
        self.onToggle = onToggle
        super.init(frame: .zero)

        keyPopUp.controlSize = .small
        keyPopUp.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        keyPopUp.isEnabled = isOn
        keyPopUp.target = self
        keyPopUp.action = #selector(keySelectionChanged(_:))
        keyPopUp.setContentHuggingPriority(.required, for: .horizontal)
        keyPopUp.setContentCompressionResistancePriority(.required, for: .horizontal)

        let popupMenu = NSMenu()
        for key in InputSwitchKey.primaryKeys {
            let item = NSMenuItem(title: key.shortTitle, action: nil, keyEquivalent: "")
            item.representedObject = key.rawValue
            popupMenu.addItem(item)
        }
        popupMenu.addItem(.separator())
        for key in InputSwitchKey.standardFunctionKeys {
            let item = NSMenuItem(title: key.shortTitle, action: nil, keyEquivalent: "")
            item.representedObject = key.rawValue
            popupMenu.addItem(item)
        }
        popupMenu.addItem(.separator())
        for key in InputSwitchKey.extendedFunctionKeys {
            let item = NSMenuItem(title: key.shortTitle, action: nil, keyEquivalent: "")
            item.representedObject = key.rawValue
            popupMenu.addItem(item)
        }
        keyPopUp.menu = popupMenu
        if let idx = popupMenu.items.firstIndex(where: { ($0.representedObject as? String) == selectedKey.rawValue }) {
            keyPopUp.selectItem(at: idx)
        }

        let arrowTitleLabel = NSTextField(labelWithString: "→ Switch Language")
        arrowTitleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        arrowTitleLabel.textColor = .labelColor
        arrowTitleLabel.lineBreakMode = .byTruncatingTail

        let rowStack = NSStackView(views: [keyPopUp, arrowTitleLabel])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 6
        rowStack.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rowStack)
        addSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rowStack.trailingAnchor.constraint(lessThanOrEqualTo: toggleSwitch.leadingAnchor, constant: -10),

            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleSwitch.widthAnchor.constraint(equalToConstant: 32),
            toggleSwitch.heightAnchor.constraint(equalToConstant: 18)
        ])
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let popupFrameInSelf = convert(keyPopUp.bounds, from: keyPopUp)
        if bounds.contains(pt) && !popupFrameInSelf.contains(pt) {
            toggleSwitch.isOn.toggle()
            keyPopUp.isEnabled = toggleSwitch.isOn
            onToggle(toggleSwitch.isOn)
        }
    }

    @objc private func keySelectionChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let key = InputSwitchKey(rawValue: raw) else { return }
        onKeyChange(key)
    }
}

@MainActor
private final class MouseButtonRowView: HoverRowView {
    private let actionPopUp: NSPopUpButton
    private let toggleSwitch: PillToggleView
    private let onActionChange: @MainActor (String) -> Void
    private let onToggle: @MainActor (Bool) -> Void

    init(
        labelText: String,
        options: [(rawValue: String, title: String)],
        selectedRawValue: String,
        isOn: Bool,
        onActionChange: @escaping @MainActor (String) -> Void,
        onToggle: @escaping @MainActor (Bool) -> Void
    ) {
        self.actionPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        self.toggleSwitch = PillToggleView(isOn: isOn)
        self.onActionChange = onActionChange
        self.onToggle = onToggle
        super.init(frame: .zero)

        let titleLabel = NSTextField(labelWithString: labelText)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        actionPopUp.controlSize = .small
        actionPopUp.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        actionPopUp.isEnabled = isOn
        actionPopUp.target = self
        actionPopUp.action = #selector(actionSelectionChanged(_:))
        actionPopUp.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        actionPopUp.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let popupMenu = NSMenu()
        for opt in options {
            let item = NSMenuItem(title: opt.title, action: nil, keyEquivalent: "")
            item.representedObject = opt.rawValue
            popupMenu.addItem(item)
        }
        actionPopUp.menu = popupMenu
        if let idx = popupMenu.items.firstIndex(where: { ($0.representedObject as? String) == selectedRawValue }) {
            actionPopUp.selectItem(at: idx)
        }

        let rowStack = NSStackView(views: [titleLabel, actionPopUp])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.spacing = 6
        rowStack.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        addSubview(rowStack)
        addSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            rowStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rowStack.trailingAnchor.constraint(lessThanOrEqualTo: toggleSwitch.leadingAnchor, constant: -10),

            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleSwitch.widthAnchor.constraint(equalToConstant: 32),
            toggleSwitch.heightAnchor.constraint(equalToConstant: 18)
        ])
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let popupFrameInSelf = convert(actionPopUp.bounds, from: actionPopUp)
        if bounds.contains(pt) && !popupFrameInSelf.contains(pt) {
            toggleSwitch.isOn.toggle()
            actionPopUp.isEnabled = toggleSwitch.isOn
            onToggle(toggleSwitch.isOn)
        }
    }

    @objc private func actionSelectionChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String else { return }
        onActionChange(raw)
    }
}

@MainActor
private final class ActionRowView: HoverRowView {
    private let checkmarkLabel: NSTextField?
    private let onClick: @MainActor () -> Void

    init(
        title: String,
        symbolName: String? = nil,
        indented: Bool = false,
        isChecked: Bool? = nil,
        shortcutHint: String? = nil,
        onClick: @escaping @MainActor () -> Void
    ) {
        self.onClick = onClick
        let checkField: NSTextField? = isChecked != nil ? NSTextField(labelWithString: (isChecked == true) ? "✓" : "") : nil
        self.checkmarkLabel = checkField
        super.init(frame: .zero)

        let leadingOffset: CGFloat = indented ? 28 : 14
        var contentLeadingAnchor = leadingAnchor
        var contentLeadingConstant = leadingOffset

        if let checkField {
            checkField.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            checkField.textColor = .labelColor
            checkField.alignment = .center
            checkField.translatesAutoresizingMaskIntoConstraints = false
            addSubview(checkField)
            NSLayoutConstraint.activate([
                checkField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingOffset - 2),
                checkField.centerYAnchor.constraint(equalTo: centerYAnchor),
                checkField.widthAnchor.constraint(equalToConstant: 14)
            ])
            contentLeadingAnchor = checkField.trailingAnchor
            contentLeadingConstant = 4
        } else if let symbolName, let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let iconView = NSImageView(image: img)
            iconView.contentTintColor = .systemOrange
            iconView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(iconView)
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingOffset),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 14),
                iconView.heightAnchor.constraint(equalToConstant: 14)
            ])
            contentLeadingAnchor = iconView.trailingAnchor
            contentLeadingConstant = 6
        }

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        var constraints: [NSLayoutConstraint] = [
            heightAnchor.constraint(equalToConstant: 26),
            titleLabel.leadingAnchor.constraint(equalTo: contentLeadingAnchor, constant: contentLeadingConstant),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ]

        if let shortcutHint {
            let hintLabel = NSTextField(labelWithString: shortcutHint)
            hintLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            hintLabel.textColor = .secondaryLabelColor
            hintLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hintLabel)
            constraints += [
                hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                hintLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: hintLabel.leadingAnchor, constant: -8)
            ]
        } else {
            constraints.append(titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14))
        }

        NSLayoutConstraint.activate(constraints)
    }

    func setChecked(_ checked: Bool) {
        checkmarkLabel?.stringValue = checked ? "✓" : ""
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick()
        }
    }
}
