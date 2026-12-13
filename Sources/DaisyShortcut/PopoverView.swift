import SwiftUI
import AppKit

struct PopoverView: View {
    @ObservedObject var state: AppState
    let onReconnectMouse: () -> Void
    let onRetryEventTap: () -> Void
    let onDismissPopover: () -> Void
    let onRelaunch: () -> Void
    let onQuit: () -> Void

    private var allPermissionsGranted: Bool {
        state.hasAccessibilityPermission && state.hasInputMonitoringPermission
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // MARK: Header
            HStack(spacing: 10) {
                if let icon = Bundle.main.image(forResource: "MenuBarIcon") ?? NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 26, height: 26)
                }
                Text("Daisy Shortcut")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(allPermissionsGranted ? Color.blue : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(allPermissionsGranted ? "Active" : "Setup Needed")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06))
                .clipShape(Capsule())
            }

            // MARK: Permissions Banner (auto-hides when granted)
            if !allPermissionsGranted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("macOS permissions are required for instant shortcuts:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.primary)

                    if !state.hasAccessibilityPermission {
                        HStack {
                            Text("Accessibility")
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Button("Grant Accessibility") {
                                onDismissPopover()
                                state.requestAccessibilityPermission()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    if !state.hasInputMonitoringPermission {
                        HStack {
                            Text("Input Monitoring")
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Button("Grant Input Monitoring") {
                                onDismissPopover()
                                state.requestInputMonitoringPermission()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Refresh") {
                            state.refreshPermissions(showFeedback: true)
                            onRetryEventTap()
                        }
                        .controlSize(.small)

                        Button("Relaunch App") {
                            onRelaunch()
                        }
                        .controlSize(.small)

                        Spacer()
                    }

                    if let note = state.permissionRefreshNote {
                        Text(note)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 1)
                )
                .cornerRadius(8)
            }

            Divider()

            // MARK: Feature 1 — Left Command -> EN/KR
            FeatureCard(
                title: "Left ⌘  →  English / Korean",
                subtitle: "Solo-tap Left Command to switch EN ↔ KR instantly",
                isOn: $state.isInputSwitchEnabled
            )

            // MARK: Feature 2 — Red Close Button -> Quit Instance
            FeatureCard(
                title: "Red Close Button  →  Quit Instance",
                subtitle: "Quit app only on its last open window (Finder excluded)",
                isOn: $state.isRedDotQuitEnabled
            )

            // MARK: Feature 3 — Logitech POP Mouse -> Window Navigation
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Logitech POP Mouse")
                                .font(.system(size: 13, weight: .semibold))
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(state.connectedMouseName != nil ? Color.green : Color.gray.opacity(0.6))
                                    .frame(width: 6, height: 6)
                                Text(state.connectedMouseName != nil ? "Connected" : "Waiting…")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                        }
                        Text("Click/↑ Mission Control · ↓ Exposé · ←/→ Desktops")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $state.isMouseGestureEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if state.isMouseGestureEnabled {
                    Divider().opacity(0.5)
                    HStack {
                        Text("Reverse Desktop Swipe")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Toggle("", isOn: $state.reverseDesktopSwipe)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    HStack(spacing: 8) {
                        Text("Sensitivity")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Slider(value: $state.gestureThreshold, in: 20...90, step: 5)
                            .controlSize(.mini)
                        Text("\(Int(state.gestureThreshold))px")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04))
            .cornerRadius(9)

            Divider()

            // MARK: Footer
            HStack {
                Toggle("Launch at Login", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))

                Spacer()

                Button("Reconnect") {
                    onReconnectMouse()
                    onRetryEventTap()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .foregroundColor(.secondary)

                Button("Quit") {
                    onQuit()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 345)
        .onAppear {
            state.refreshPermissions()
        }
    }
}

private struct FeatureCard: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(10)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(9)
    }
}
