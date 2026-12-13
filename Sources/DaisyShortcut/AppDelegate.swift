import AppKit
import ApplicationServices
import IOKit.hid

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var permissionTimer: Timer?

    private weak var reverseSwipeItem: NSMenuItem?
    private weak var sensitivityMenuItem: NSMenuItem?

    private static let sensitivityOptions: [Double] = [20, 30, 40, 50, 60, 75, 90]

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure background menu-bar agent (no Dock icon)
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()

        // Start core engines
        _ = InputSwitcher.shared
        _ = RedDotQuitter.shared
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

    // MARK: - Status Item & Native NSMenu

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
        }

        menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        AppState.shared.refreshPermissions()
        rebuildMenu()
    }

    private func rebuildMenu() {
        let state = AppState.shared
        let allGranted = state.hasAccessibilityPermission && state.hasInputMonitoringPermission

        menu.removeAllItems()
        reverseSwipeItem = nil
        sensitivityMenuItem = nil

        // Header status
        let statusTitle = allGranted
            ? "Daisy Shortcut  ●  Active"
            : "Daisy Shortcut  ●  Setup Needed"
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        // Permissions section (auto-hides once both are granted)
        if !allGranted {
            if state.hasAccessibilityPermission {
                let axOk = NSMenuItem(title: "✓ Accessibility: Granted", action: nil, keyEquivalent: "")
                axOk.isEnabled = false
                menu.addItem(axOk)
            } else {
                let axItem = NSMenuItem(
                    title: "Grant Accessibility…",
                    action: #selector(grantAccessibility(_:)),
                    keyEquivalent: ""
                )
                axItem.target = self
                axItem.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                menu.addItem(axItem)
            }

            if state.hasInputMonitoringPermission {
                let imOk = NSMenuItem(title: "✓ Input Monitoring: Granted", action: nil, keyEquivalent: "")
                imOk.isEnabled = false
                menu.addItem(imOk)
            } else {
                let imItem = NSMenuItem(
                    title: "Grant Input Monitoring…",
                    action: #selector(grantInputMonitoring(_:)),
                    keyEquivalent: ""
                )
                imItem.target = self
                imItem.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                menu.addItem(imItem)
            }

            let refreshItem = NSMenuItem(
                title: "Refresh Permissions",
                action: #selector(refreshPermissions(_:)),
                keyEquivalent: ""
            )
            refreshItem.target = self
            menu.addItem(refreshItem)

            let relaunchItem = NSMenuItem(
                title: "Relaunch App (apply new permissions)",
                action: #selector(relaunchApp(_:)),
                keyEquivalent: ""
            )
            relaunchItem.target = self
            menu.addItem(relaunchItem)

            menu.addItem(.separator())
        }

        // Feature 1: Right Command -> EN/KR (clickable native toggle switch)
        menu.addItem(makeToggleMenuItem(
            title: "Right ⌘ → English / Korean",
            subtitle: "Solo-tap Right Command to switch EN ↔ KR",
            isOn: state.isInputSwitchEnabled
        ) { isOn in
            AppState.shared.isInputSwitchEnabled = isOn
        })

        // Feature 2: Red Close Button -> Quit Instance (clickable native toggle switch)
        menu.addItem(makeToggleMenuItem(
            title: "Red Close Button → Quit Instance",
            subtitle: "Quit app on last open window (Finder excluded)",
            isOn: state.isRedDotQuitEnabled
        ) { isOn in
            AppState.shared.isRedDotQuitEnabled = isOn
        })

        // Feature 3: Logitech POP Mouse (clickable native toggle switch)
        let mouseStatus = state.connectedMouseName != nil ? "Connected" : "Waiting…"
        menu.addItem(makeToggleMenuItem(
            title: "Logitech POP Mouse (\(mouseStatus))",
            subtitle: "Click/↑ Mission Control · ↓ Exposé · ←/→ Desktops",
            isOn: state.isMouseGestureEnabled
        ) { [weak self] isOn in
            AppState.shared.isMouseGestureEnabled = isOn
            self?.reverseSwipeItem?.isHidden = !isOn
            self?.sensitivityMenuItem?.isHidden = !isOn
        })

        let reverseItem = NSMenuItem(
            title: "Reverse Desktop Swipe",
            action: #selector(toggleReverseSwipe(_:)),
            keyEquivalent: ""
        )
        reverseItem.target = self
        reverseItem.indentationLevel = 1
        reverseItem.state = state.reverseDesktopSwipe ? .on : .off
        reverseItem.isHidden = !state.isMouseGestureEnabled
        menu.addItem(reverseItem)
        reverseSwipeItem = reverseItem

        let sensitivityMenu = NSMenu()
        for px in Self.sensitivityOptions {
            let opt = NSMenuItem(
                title: "\(Int(px)) px",
                action: #selector(selectSensitivity(_:)),
                keyEquivalent: ""
            )
            opt.target = self
            opt.tag = Int(px)
            opt.state = (Int(state.gestureThreshold.rounded()) == Int(px)) ? .on : .off
            sensitivityMenu.addItem(opt)
        }
        let sensitivityItem = NSMenuItem(
            title: "Gesture Sensitivity (\(Int(state.gestureThreshold)) px)",
            action: nil,
            keyEquivalent: ""
        )
        sensitivityItem.indentationLevel = 1
        sensitivityItem.submenu = sensitivityMenu
        sensitivityItem.isHidden = !state.isMouseGestureEnabled
        menu.addItem(sensitivityItem)
        sensitivityMenuItem = sensitivityItem

        menu.addItem(.separator())

        // Launch at Login
        let loginItem = NSMenuItem(
            title: "Launch at Login",
            action: #selector(toggleLaunchAtLogin(_:)),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = state.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        // Reconnect
        let reconnectItem = NSMenuItem(
            title: "Reconnect Mouse & Shortcuts",
            action: #selector(reconnectAll(_:)),
            keyEquivalent: ""
        )
        reconnectItem.target = self
        menu.addItem(reconnectItem)

        menu.addItem(.separator())

        // Quit
        let quitItem = NSMenuItem(
            title: "Quit Daisy Shortcut",
            action: #selector(quitApp(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeToggleMenuItem(
        title: String,
        subtitle: String,
        isOn: Bool,
        onToggle: @escaping @MainActor (Bool) -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = ToggleMenuItemView(title: title, subtitle: subtitle, isOn: isOn, onToggle: onToggle)
        return item
    }

    // MARK: - Actions

    @objc private func grantAccessibility(_ sender: Any?) {
        AppState.shared.requestAccessibilityPermission()
    }

    @objc private func grantInputMonitoring(_ sender: Any?) {
        AppState.shared.requestInputMonitoringPermission()
    }

    @objc private func refreshPermissions(_ sender: Any?) {
        AppState.shared.refreshPermissions()
        startEngines()
        startPermissionPollingIfNeeded()
    }

    @objc private func relaunchApp(_ sender: Any?) {
        AppState.shared.relaunchApp()
    }

    @objc private func toggleReverseSwipe(_ sender: Any?) {
        AppState.shared.reverseDesktopSwipe.toggle()
    }

    @objc private func selectSensitivity(_ sender: NSMenuItem) {
        AppState.shared.gestureThreshold = Double(sender.tag)
    }

    @objc private func toggleLaunchAtLogin(_ sender: Any?) {
        AppState.shared.setLaunchAtLogin(!AppState.shared.launchAtLogin)
    }

    @objc private func reconnectAll(_ sender: Any?) {
        startEngines()
        startPermissionPollingIfNeeded()
    }

    @objc private func quitApp(_ sender: Any?) {
        NSApp.terminate(nil)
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

// MARK: - Native Clickable Toggle Row for NSMenu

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
private final class ToggleMenuItemView: NSView {
    private let toggleSwitch: PillToggleView
    private let onToggle: @MainActor (Bool) -> Void
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, subtitle: String, isOn: Bool, onToggle: @escaping @MainActor (Bool) -> Void) {
        self.toggleSwitch = PillToggleView(isOn: isOn)
        self.onToggle = onToggle
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 42))

        wantsLayer = true

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        let subtitleLabel = NSTextField(labelWithString: subtitle)
        subtitleLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.translatesAutoresizingMaskIntoConstraints = false

        addSubview(textStack)
        addSubview(toggleSwitch)

        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: toggleSwitch.leadingAnchor, constant: -10),

            toggleSwitch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggleSwitch.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggleSwitch.widthAnchor.constraint(equalToConstant: 32),
            toggleSwitch.heightAnchor.constraint(equalToConstant: 18)
        ])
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

    override func mouseDown(with event: NSEvent) {
        // Capture mouseDown so mouseUp is reliably delivered to this custom NSMenuItem view.
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            toggleSwitch.isOn.toggle()
            onToggle(toggleSwitch.isOn)
        }
    }
}
