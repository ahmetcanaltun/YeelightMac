//
//  Views.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

// MARK: - Components

/// A permission macOS has refused, with the way to grant it and a way to carry
/// on without it.
///
/// Both permissions this app needs are refused silently: screen capture returns
/// an error the user never asked for, and a blocked local network simply finds
/// nothing. A card is the difference between "this app is broken" and "this app
/// is waiting for you", and the second line matters as much as the button —
/// nobody should have to grant a permission to use the parts that do not need
/// one.
struct PermissionCard: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    /// The System Settings pane to open. Nothing draws the button without one.
    let settings: URL?
    /// What still works if the answer is no.
    let alternative: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            HStack(spacing: Theme.Space.small) {
                Image(systemName: "hand.raised")
                    .role(.body, tint: .orange)
                Text(title).role(.body)
            }

            Text(message)
                .role(.caption)
                .fixedSize(horizontal: false, vertical: true)

            if let settings {
                Button("Open System Settings") { NSWorkspace.shared.open(settings) }
                    .controlSize(.small)
            }

            if let alternative {
                Text(alternative)
                    .role(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Space.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Fill.plain)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
    }

    /// The panes, as URLs rather than as anything the system will validate for
    /// us: an unopenable one fails quietly, so both are worth reading twice.
    enum Pane {
        static let screenRecording = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        static let localNetwork = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")
    }
}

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

            if ambient.needsScreenRecording {
                PermissionCard(
                    title: "Screen Recording is off",
                    message: "Matching the light to your screen means reading what is on it, which macOS only allows with permission. Grant it in Privacy & Security, then switch this back on.",
                    settings: PermissionCard.Pane.screenRecording,
                    alternative: "Effects need no permission at all — they are generated here or run on the light itself.")
            } else if let message = statusMessage {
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

/// The round colour button, and whatever it opens.
///
/// Shared, because there are now two lights that can have a colour: a bulb's
/// own channel and a bar's ambilight. They differ only in which command the
/// change is sent with.
struct ColorSwatch<Picker: View>: View {
    let hue: Double
    let saturation: Double
    @ViewBuilder let picker: () -> Picker

    @State private var isShowingPicker = false

    var body: some View {
        Button { isShowingPicker.toggle() } label: {
            Circle()
                .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                .frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Select color")
        .popover(isPresented: $isShowingPicker, arrowEdge: .bottom) {
            picker()
        }
    }
}

/// Hue, saturation, and what the two come to.
struct ColorPickerBody: View {
    @Binding var hue: Double
    @Binding var saturation: Double
    let onChanged: () -> Void

    var body: some View {
        VStack(spacing: Theme.Space.large) {
            Text("Color").role(.title)

            VStack(alignment: .leading, spacing: Theme.Space.small) {
                Text("Hue").role(.caption)
                HueSlider(hue: $hue, onChanged: onChanged)
                    .frame(height: 28)
            }

            VStack(alignment: .leading, spacing: Theme.Space.small) {
                Text("Saturation").role(.caption)
                SaturationSlider(hue: hue, saturation: $saturation, onChanged: onChanged)
                    .frame(height: 28)
            }

            RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                .frame(height: 40)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.medium)
                    .strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
        }
        .padding()
        .frame(width: 220)
    }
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

