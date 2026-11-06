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
        static let accessibility = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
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

/// Daylight tracking, where you can see whether it is doing anything.
///
/// A switch on a settings page cannot answer "is this working?". The tracker
/// spends most of its time deliberately idle — the light is off, or an effect
/// owns the colour — and from outside that is indistinguishable from a feature
/// that quietly broke. So this shows the temperature it wants, the colour that
/// is, and in words what it is doing about it.
struct DaylightSection: View {
    @ObservedObject var tracker: DaylightTracker
    @EnvironmentObject var settings: AppSettings

    /// Redraws the "now" line without waiting for the tracker, which only
    /// speaks every five minutes.
    @State private var now = Date()
    private let tick = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            SectionLabel("DAYLIGHT") {
                Toggle("", isOn: $settings.followDaylight)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .accessibilityLabel("Follow the time of day")
            }

            if settings.followDaylight {
                HStack(spacing: Theme.Space.small) {
                    // The temperature as the colour it is, which says more at a
                    // glance than the number beside it.
                    Circle()
                        .fill(Color(packedRGB: ColorConversion.rgb(kelvin: kelvin)))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Theme.Stroke.hairline, lineWidth: 1))
                        .accessibilityHidden(true)

                    Text(verbatim: "\(kelvin) K").role(.body)

                    Spacer(minLength: 0)

                    if let applied = tracker.lastApplied {
                        Text("Set \(applied, style: .relative) ago")
                            .role(.caption)
                            .monospacedDigit()
                    }
                }
            }

            Text(explanation)
                .role(.caption, tint: tint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onReceive(tick) { now = $0 }
    }

    /// Read through `now` so the timer above actually redraws this.
    private var kelvin: Int { settings.daylight.kelvin(at: now) }

    private var explanation: LocalizedStringKey {
        switch tracker.activity {
        case .off:
            return "Cooler through the day, warmer towards the evening. The hours are yours to choose in Settings."
        case .disconnected:
            return "Waiting for the light."
        case .waitingForAnotherSource:
            return "Waiting: screen matching or an effect is driving the colour, and those win."
        case .waitingForTheLight:
            return "Waiting: the light is off. It will come on at the right temperature."
        case .pausedByHand:
            return "Paused: you set the colour yourself. It takes over again the next time the light is switched on."
        case .tracking:
            return "Following the day on both the light and the ambilight."
        }
    }

    private var tint: Color? {
        tracker.activity == .tracking ? .accentColor : nil
    }
}

/// A section heading whose accessory is the light's own power switch.
///
/// Built on ``SectionLabel`` rather than laying out its own row, because there
/// were two heading styles on one screen: this one at `.headline` and every
/// other section at `.caption2` semibold. Two sizes for the same rank is the
/// most visible way a panel reads as unconsidered.
///
/// The switch stays at its full size while the ambilight and daylight ones are
/// `.mini`. That is not an oversight — those turn a feature on, this turns the
/// light on, and it is the control the app exists for.
struct SectionHeader: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        SectionLabel(title) {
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

/// Where the thumb's centre sits for a value. The inverse of ``sliderValue``.
func sliderThumbCenter(for value: Double, width: CGFloat) -> CGFloat {
    sliderThumbSize / 2 + value * max(0, width - sliderThumbSize)
}

/// How far a press landed from the thumb's centre, or `nil` when it landed on
/// the track instead.
///
/// This is the difference between grabbing something and pointing at it. A
/// press on the track means "put it here", so the thumb should jump. A press on
/// the thumb means "take hold of this", and jumping it so its centre snaps
/// under the pointer moves the colour before the drag has started — the value
/// changes as a side effect of touching the control. Holding the offset for the
/// rest of the drag keeps the grabbed point under the pointer.
func sliderGrabOffset(pressedAt x: CGFloat, value: Double, width: CGFloat) -> CGFloat? {
    let distance = x - sliderThumbCenter(for: value, width: width)
    guard abs(distance) <= sliderThumbSize / 2 else { return nil }
    return distance
}

/// The drag both colour sliders use.
///
/// Shared because the two were already near-copies of each other, and a grab
/// offset that only one of them honours is worse than neither having it.
private struct SliderDrag: ViewModifier {
    @Binding var value: Double
    let width: CGFloat
    let onCommit: () -> Void

    /// Set on the first change of a drag and cleared when it ends, so it also
    /// serves as "a drag is in progress".
    @State private var grabOffset: CGFloat?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            // minimumDistance 0 means this also fires for a plain tap, so no
            // additional TapGesture is needed (that would send the command twice).
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if grabOffset == nil {
                            grabOffset = sliderGrabOffset(pressedAt: drag.startLocation.x,
                                                          value: value,
                                                          width: width) ?? 0
                        }
                        value = sliderValue(at: drag.location.x - (grabOffset ?? 0),
                                            width: width)
                    }
                    .onEnded { _ in
                        grabOffset = nil
                        onCommit()
                    }
            )
    }
}

private extension View {
    func sliderDrag(value: Binding<Double>,
                    width: CGFloat,
                    onCommit: @escaping () -> Void) -> some View {
        modifier(SliderDrag(value: value, width: width, onCommit: onCommit))
    }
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
                .overlay(Circle().strokeBorder(Theme.Stroke.hairline, lineWidth: 1))
                // Drawn at 24 and pressed at 32. The extra ring is on the
                // trailing side of a row that has the room, so it does not run
                // into the slider it sits beside — two hit areas that overlap
                // are worse than one that is small.
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(PressableButtonStyle())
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
                    .strokeBorder(Theme.Stroke.hairline, lineWidth: 1))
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
                // A capsule, not a rounded rectangle: the thumb is a circle,
                // and a track with a fixed 8pt radius is less round than the
                // thing sliding along it at every height this is used at.
                Capsule()
                    .fill(rainbowGradient)

                // Thumb
                Circle()
                    .fill(Color(hue: hue, saturation: 1, brightness: 1))
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 1)
                    .frame(width: sliderThumbSize, height: sliderThumbSize)
                    .offset(x: hue * (geometry.size.width - sliderThumbSize))
            }
            .sliderDrag(value: $hue, width: geometry.size.width, onCommit: onChanged)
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
                // Capsule for the same reason as the hue track above.
                Capsule()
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
            .sliderDrag(value: $saturation, width: geometry.size.width, onCommit: onChanged)
        }
    }
}

/// Press and hover feedback for the app's own buttons.
///
/// Every custom control here is `.buttonStyle(.plain)`, which removes AppKit's
/// highlight and puts nothing in its place: a preset chip was visually a label,
/// and nothing happened between the click and the light changing — which over a
/// LAN is long enough to click a second time.
///
/// Scale rather than a background change, because these four wrap four
/// different shapes and one of them is a swatch showing the light's actual
/// colour. Tinting that one would be the control lying about its own value.
/// `0.96` on press; anything under `0.95` reads as a flinch.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pressable(configuration: configuration)
    }

    /// Nested because hover needs `@State`, which a `ButtonStyle` cannot hold.
    private struct Pressable: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .scaleEffect(scale)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .onHover { isHovering = $0 }
        }

        private var scale: CGFloat {
            if configuration.isPressed { return 0.96 }
            return isHovering ? 1.02 : 1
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
        .buttonStyle(PressableButtonStyle())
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
        .buttonStyle(PressableButtonStyle())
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

