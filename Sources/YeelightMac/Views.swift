//
//  Views.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The quick panel behind the menu bar icon.
///
/// Deliberately a subset: the full surface lives in the main window, and which
/// sections appear here is the user's choice (``PopoverSettings``).
struct PopoverView: View {
    @EnvironmentObject var vm: AppViewModel
    @EnvironmentObject var popoverSettings: PopoverSettings
    @EnvironmentObject var router: WindowRouter
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            if let controller = vm.controller {
                DeviceHeader(controller: controller, devices: vm.devices, onSelect: vm.select)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                Divider()
                content(for: controller)
                    .id(controller.device.id) // rebuild cleanly on device switch
            } else {
                searchingView
            }

            Divider()
            footerView
        }
        .frame(width: 360)
        .background(Material.ultraThin)
    }

    @ViewBuilder
    private func content(for controller: LightController) -> some View {
        PopoverContent(controller: controller, sections: popoverSettings.visibleSections)
    }

    private var searchingView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.2)
                .accessibilityLabel("Searching for devices")
            Text("Searching...")
                .font(.callout)
                .foregroundColor(.secondary)

            Button("Retry") { vm.rescan() }
                .buttonStyle(.bordered)
                .accessibilityHint("Search for devices again")
        }
        .frame(height: 200)
        .frame(maxWidth: .infinity)
    }

    private var footerView: some View {
        HStack {
            Button { openMainWindow(on: .control) } label: {
                Image(systemName: "macwindow")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open main window")

            Spacer()

            Button { openMainWindow(on: .settings) } label: {
                Image(systemName: "gear")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")

            Spacer()

            Button { vm.controller?.refreshState() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh")
            .accessibilityHint("Refresh device state")

            Spacer()

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .accessibilityHint("Quit application")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        // Color.primary adapts to the appearance; a hardcoded black is invisible
        // against the dark-mode background.
        .background(Color.primary.opacity(0.03))
    }

    /// Opens the window on a given tab. Settings live there now, so the gear
    /// simply picks a destination rather than opening a second window.
    private func openMainWindow(on tab: WindowRouter.Tab) {
        router.tab = tab
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: MainWindow.id)
    }
}

/// The popover's middle section, in whichever state the device is in.
///
/// Separate view because it holds an `@ObservedObject`: `LightController` is
/// nested inside `AppViewModel`, and a view that only observes the latter never
/// re-renders when the connection or the light changes.
private struct PopoverContent: View {
    @ObservedObject var controller: LightController
    let sections: Set<ControlSection>

    var body: some View {
        Group {
            switch controller.status {
            case .connected where controller.stateLoaded:
                ScrollView {
                    VStack(spacing: 16) {
                        if let error = controller.lastError {
                            ErrorBanner(message: error)
                        }
                        LightControls(controller: controller, sections: sections)
                    }
                    .padding(20)
                }
                // A `ScrollView` is flexible vertically, and the popover window
                // sizes itself to its content — with no bound of its own it
                // resolved to zero height and the panel came up empty. The floor
                // is what fixes that; the ceiling keeps a long device from
                // producing a popover taller than the screen.
                .frame(minHeight: 220, maxHeight: 520)

            case .connected, .connecting, .reconnecting:
                message {
                    ProgressView().scaleEffect(1.2)
                    Text(loadingMessage)
                        .font(.callout)
                        .foregroundColor(.secondary)
                    Button("Refresh") { controller.refreshState() }
                        .buttonStyle(.bordered)
                }

            case .error, .disconnected:
                message {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 32))
                        .foregroundColor(.orange)
                    Text(controller.lastError ?? "Connection failed")
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Retry") { controller.connect() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private var loadingMessage: LocalizedStringKey {
        switch controller.status {
        case .connecting: "Connecting..."
        case .reconnecting: "Connection dropped. Reconnecting..."
        default: "Loading state..."
        }
    }

    private func message<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 16) { content() }
            .padding(.horizontal, 20)
            .frame(height: 200)
            .frame(maxWidth: .infinity)
    }
}


// MARK: - Components

/// Screen matching. Nested `ObservableObject`, so it takes its own
/// `@ObservedObject` rather than reaching through the controller.
struct AmbientSection: View {
    @ObservedObject var ambient: AmbientSync

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            SectionLabel("SCREEN MATCH") {
                // Not `isRunning`: the same object also drives our own effects,
                // and this switch must not read as on because one is playing.
                Toggle("", isOn: Binding(
                    get: { ambient.isMatchingScreen },
                    set: { $0 ? ambient.start(.screen) : ambient.stop() }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("Match the light to the screen")
            }

            if let message = statusMessage {
                Text(message)
                    .role(.caption, tint: ambient.lastError == nil ? nil : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusMessage: LocalizedStringKey? {
        if ambient.lastError != nil {
            // The message is the device's or the system's, so it goes through
            // `LocalizedStringKey(stringLiteral:)` unlocalized rather than
            // pretending to be a translatable string.
            return LocalizedStringKey(ambient.lastError ?? "")
        }
        switch ambient.mode {
        case .segmented(let zones, true):
            return "Matching \(zones) sections of the light to the screen, in real time."
        case .segmented(let zones, false):
            return "Matching \(zones) sections of the light, about once a second."
        case .streaming:
            return "Following the screen in real time."
        case .paced:
            return "This light has no fast channel, so colours fade over two seconds."
        // An effect is running, so this section is idle and says what it does.
        case .effect, nil:
            return "Matches the light to the average colour of your screen."
        }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title).role(.title)
            Spacer()
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}

struct StatusDot: View {
    let status: ConnectionStatus

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: Theme.Space.small, height: Theme.Space.small)
    }

    private var color: Color {
        switch status {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .error: .red
        case .disconnected: .gray
        }
    }
}

/// Shown while connected but something went wrong anyway.
///
/// A command that fails on a live connection used to leave no trace at all:
/// `lastError` was only ever rendered on the error screen, which a connected
/// device never reaches.
struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .role(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.small)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
    }
}

/// Diameter of the draggable thumb shared by the colour sliders. The track is
/// inset by this amount so the thumb stays fully inside the slider bounds.
private let sliderThumbSize: CGFloat = 22

/// Maps a drag location to a 0...1 value, compensating for the thumb radius so
/// the thumb centre sits exactly under the pointer instead of lagging behind it.
/// Internal rather than private so the mapping can be unit tested.
func sliderValue(at x: CGFloat, width: CGFloat) -> Double {
    let travel = width - sliderThumbSize
    guard travel > 0 else { return 0 }
    return min(1, max(0, (x - sliderThumbSize / 2) / travel))
}

struct HueSlider: View {
    @Binding var hue: Double
    let onChanged: () -> Void

    private let rainbowGradient = LinearGradient(
        colors: stride(from: 0.0, through: 1.0, by: 0.05).map {
            Color(hue: $0, saturation: 1, brightness: 1)
        },
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                // Rainbow background
                RoundedRectangle(cornerRadius: 8)
                    .fill(rainbowGradient)

                // Thumb
                Circle()
                    .fill(Color(hue: hue, saturation: 1, brightness: 1))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1)
                    .frame(width: sliderThumbSize, height: sliderThumbSize)
                    .offset(x: hue * (geometry.size.width - sliderThumbSize))
            }
            .contentShape(Rectangle())
            // minimumDistance 0 means this also fires for a plain tap, so no
            // additional TapGesture is needed (that would send the command twice).
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        hue = sliderValue(at: value.location.x, width: geometry.size.width)
                    }
                    .onEnded { _ in
                        onChanged()
                    }
            )
        }
    }
}

struct SaturationSlider: View {
    let hue: Double
    @Binding var saturation: Double
    let onChanged: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                // Saturation gradient (white to full color)
                RoundedRectangle(cornerRadius: 8)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white,
                                Color(hue: hue, saturation: 1, brightness: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                // Thumb
                Circle()
                    .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1)
                    .frame(width: sliderThumbSize, height: sliderThumbSize)
                    .offset(x: saturation * (geometry.size.width - sliderThumbSize))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        saturation = sliderValue(at: value.location.x, width: geometry.size.width)
                    }
                    .onEnded { _ in
                        onChanged()
                    }
            )
        }
    }
}

struct PillButton: View {
    let label: LocalizedStringKey
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .role(.caption, tint: isSelected ? .white : .primary)
                .padding(.horizontal, Theme.Space.medium)
                .padding(.vertical, Theme.Space.tight)
                .background(isSelected ? Color.accentColor : Theme.Fill.strong)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// One tappable thing to apply: a preset, a timer, an effect.
///
/// The `preview` slot is what an effect pill puts under its name — a strip of
/// the colours it will actually produce. Optional rather than always present
/// because a preset or a sleep timer has nothing to animate.
struct ScenePill<Preview: View>: View {
    let name: LocalizedStringKey
    let icon: String
    /// Filled in when this pill is the one currently running. Effects can be
    /// switched between, so which is playing has to be visible.
    var isActive = false
    let action: () -> Void
    @ViewBuilder var preview: () -> Preview

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Theme.Space.small) {
                HStack(spacing: Theme.Space.small) {
                    Image(systemName: icon)
                    Text(name)
                    Spacer(minLength: 0)
                }
                .role(.body)
                preview()
            }
            .padding(.horizontal, Theme.Space.medium)
            .padding(.vertical, Theme.Space.small)
            .background(isActive ? Color.accentColor.opacity(0.25) : Theme.Fill.plain)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

extension ScenePill where Preview == EmptyView {
    init(name: LocalizedStringKey,
         icon: String,
         isActive: Bool = false,
         action: @escaping () -> Void) {
        self.init(name: name, icon: icon, isActive: isActive,
                  action: action, preview: { EmptyView() })
    }
}

