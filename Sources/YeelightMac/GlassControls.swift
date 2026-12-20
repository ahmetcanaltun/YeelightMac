//
//  GlassControls.swift
//  YeelightMac
//
//  The pieces both the popover and the window are built from.
//

import SwiftUI
import YeelightKit

// MARK: - Paced sliders

/// A slider's own copy of a value, kept in step with the light and sent back
/// to it through ``LightController``'s pacing.
///
/// There are now two places with a brightness slider — the popover and the
/// window — and the rules for what each movement sends are easy to get subtly
/// wrong, so they live here once:
///
/// - while a hand is on the slider, every change is a `.drag` and the pacer
///   decides what actually goes out;
/// - letting go sends the value once more as `.final`, the one that has to land;
/// - a change with no drag behind it is the keyboard or VoiceOver, sent as
///   `.step` so key repeat is paced and released once the keys go still;
/// - a change that matches what the light already holds came *from* the light
///   — the sync below — and is not sent back.
///
/// The content builder gets the value and the editing callback, so each caller
/// lays the slider out its own way without restating any of that.
struct PacedControl<Content: View>: View {
    /// What the light currently holds, already clamped into the slider's range.
    let deviceValue: Int
    let send: (Int, LightController.Pacing) -> Void
    @ViewBuilder let content: (Binding<Double>, @escaping (Bool) -> Void) -> Content

    @State private var value: Double = 0
    @State private var isEditing = false

    var body: some View {
        content($value, setEditing)
            .onAppear { value = Double(deviceValue) }
            .onChange(of: deviceValue) { _, new in
                // The device confirming an older value mid-drag would yank the
                // thumb back under the pointer.
                guard !isEditing else { return }
                value = Double(new)
            }
            .onChange(of: value) { _, new in
                let sent = Int(new)
                if isEditing {
                    send(sent, .drag)
                } else if sent != deviceValue {
                    send(sent, .step)
                }
            }
    }

    private func setEditing(_ editing: Bool) {
        isEditing = editing
        // The release is the value that has to land, so it bypasses the
        // pacing the drag went through.
        if !editing { send(Int(value), .final) }
    }
}

/// The line above a slider: what it sets on the left, where it is on the right.
struct SliderHeader: View {
    let title: LocalizedStringKey
    /// Already formatted — a percentage or a Kelvin value, neither of which is
    /// a translatable string.
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(verbatim: value)
                .font(.caption.weight(.semibold))
                // The value changes under the pointer; proportional digits
                // would make the label shuffle sideways as it does.
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .accessibilityHidden(true)
    }
}

/// A brightness slider with its header, sun icons either side.
struct BrightnessSlider: View {
    let title: LocalizedStringKey
    let deviceValue: Int
    let send: (Int, LightController.Pacing) -> Void

    var body: some View {
        PacedControl(deviceValue: deviceValue, send: send) { value, editing in
            VStack(spacing: 6) {
                SliderHeader(title: title, value: "\(Int(value.wrappedValue))%")
                HStack(spacing: Theme.Space.small) {
                    Image(systemName: "sun.min")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: value, in: 1...100, onEditingChanged: editing)
                        .tint(Theme.amber)
                        .accessibilityLabel(title)
                        .accessibilityValue("\(Int(value.wrappedValue))%")
                    Image(systemName: "sun.max")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

/// A colour temperature slider whose track is drawn in the colours it sets.
struct TemperatureSlider: View {
    let deviceKelvin: Int
    let send: (Int, LightController.Pacing) -> Void

    /// The range every Yeelight white channel advertised so far accepts.
    static let range: ClosedRange<Double> = 1700...6500

    var body: some View {
        // Clamped into the range, or a device that has not reported a
        // temperature yet would be sent one the moment this appears.
        PacedControl(deviceValue: max(Int(Self.range.lowerBound), deviceKelvin), send: send) { value, editing in
            VStack(spacing: 6) {
                SliderHeader(title: "Temperature", value: "\(Int(value.wrappedValue))K")
                GradientSlider(value: value, range: Self.range, step: 100,
                               gradient: Self.gradient, onEditingChanged: editing)
                    .accessibilityLabel("Color temperature")
                    .accessibilityValue("\(Int(value.wrappedValue)) Kelvin")
            }
        }
    }

    /// Warm to cool through the same conversion the light line uses, so the
    /// track and the drawing of the light agree about what 2700 K looks like.
    static let gradient = LinearGradient(
        colors: stride(from: range.lowerBound, through: range.upperBound, by: 400).map {
            Color(packedRGB: ColorConversion.rgb(kelvin: Int($0)))
        },
        startPoint: .leading, endPoint: .trailing)
}

// MARK: - Glass

extension View {
    /// A rounded glass group: several related controls sharing one piece of
    /// glass rather than each carrying its own blur.
    func glassGroup(padding: CGFloat = Theme.Space.medium) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.group))
    }

    /// A flat card for the window: a quiet fill and a hairline, so the glass
    /// controls inside it are the only glass in the group.
    ///
    /// Glass on glass reads as a smear — the inner layer refracts the outer
    /// one — so a group is either a glass surface holding plain controls (the
    /// popover's groups) or a flat surface holding glass controls (this).
    func flatCard(padding: CGFloat = 14) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Fill.plain,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.group))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.group)
                .strokeBorder(Theme.Stroke.hairline.opacity(0.5), lineWidth: 0.5))
    }

    /// `.glassProminent` tinted amber when `isOn`, plain `.glass` otherwise.
    ///
    /// The two styles are different types, so the choice has to be made here
    /// rather than with a ternary at every call site.
    @ViewBuilder
    func glassButton(prominent: Bool) -> some View {
        if prominent {
            self.buttonStyle(.glassProminent).tint(Theme.amber)
        } else {
            self.buttonStyle(.glass)
        }
    }
}

/// The round power button: amber glass when the light is on, clear glass when
/// it is off.
struct PowerButton: View {
    let isOn: Bool
    var diameter: CGFloat = 38
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: diameter * 0.42, weight: .semibold))
                .frame(width: diameter * 0.62, height: diameter * 0.62)
        }
        .glassButton(prominent: isOn)
        .buttonBorderShape(.circle)
        .controlSize(diameter >= 34 ? .large : .regular)
        .accessibilityLabel(isOn ? "Turn off" : "Turn on")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The light's product glyph on a small glass tile.
extension YeelightDevice {
    var deviceIcon: Image {
        ProductFacts.usesMonitorLightIcon(for: self)
            ? Image("MonitorLight").renderingMode(.template)
            : Image(systemName: symbolName)
    }
}

struct DeviceGlyph: View {
    let icon: Image
    var size: CGFloat = 34

    var body: some View {
        icon
            .font(.system(size: size * 0.48))
            .foregroundStyle(Theme.amber)
            .frame(width: size, height: size)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.large))
            .accessibilityHidden(true)
    }
}

// MARK: - Colour

/// Hue across, saturation down: the whole colour wheel a light can show, laid
/// flat so one drag reaches any of it.
///
/// Brightness is not on it. The light has its own brightness, and a pad with
/// a dark corner would offer colours the device would only ever show as dim.
///
/// Two axes, so it is two controls to VoiceOver — a hue and a saturation, each
/// adjustable on its own — and the arrow keys move it while it has focus:
/// left and right for hue, up and down for saturation.
struct HueSaturationPad: View {
    @Binding var hue: Double
    @Binding var saturation: Double
    /// Called once a drag ends, or once the keys go still. Colours are
    /// commands, and sending one per point — or per key repeat — would spend a
    /// minute's quota crossing the pad.
    let onCommit: () -> Void

    @State private var keyCommit: Task<Void, Never>?

    @FocusState private var focused: Bool
    private static let spectrum = (0...72).map {
        Color(hue: Double($0) / 72, saturation: 1, brightness: 1)
    }
    private static let inset: CGFloat = 11
    private static let hueStep = 1.0 / 36
    private static let saturationStep = 0.05

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                LinearGradient(colors: Self.spectrum,
                               startPoint: UnitPoint(x: Self.inset / max(1, size.width), y: 0),
                               endPoint: UnitPoint(x: 1 - Self.inset / max(1, size.width), y: 0))
                    .overlay {
                        LinearGradient(colors: [.white.opacity(0), .white],
                                       startPoint: UnitPoint(x: 0, y: Self.inset / max(1, size.height)),
                                       endPoint: UnitPoint(x: 0, y: 1 - Self.inset / max(1, size.height)))
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.white.opacity(focused ? 0.55 : 0.2), lineWidth: 1))

                Circle()
                    .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .frame(width: 20, height: 20)
                    // Inset by the reticle's radius so it never hangs off
                    // the pad's edge at full hue or saturation.
                    .position(x: Self.inset + hue * (size.width - 2 * Self.inset),
                              y: Self.inset + (1 - saturation) * (size.height - 2 * Self.inset))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let width = max(1, size.width - 2 * Self.inset)
                        let height = max(1, size.height - 2 * Self.inset)
                        hue = min(1, max(0, (drag.location.x - Self.inset) / width))
                        saturation = 1 - min(1, max(0, (drag.location.y - Self.inset) / height))
                    }
                    .onEnded { _ in onCommit() }
            )
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { nudge(hue: -1); return .handled }
        .onKeyPress(.rightArrow) { nudge(hue: 1); return .handled }
        .onKeyPress(.upArrow) { nudge(saturation: 1); return .handled }
        .onKeyPress(.downArrow) { nudge(saturation: -1); return .handled }
        .accessibilityRepresentation {
            // Each step is a deliberate VoiceOver gesture rather than key
            // repeat, so it is sent as it is made.
            VStack {
                Slider(value: Binding(get: { hue }, set: { hue = $0; onCommit() }),
                       in: 0...1, step: Self.hueStep) {
                    Text("Hue")
                }
                .accessibilityValue("\(Int(hue * 360)) degrees")
                Slider(value: Binding(get: { saturation }, set: { saturation = $0; onCommit() }),
                       in: 0...1, step: Self.saturationStep) {
                    Text("Saturation")
                }
                .accessibilityValue("\(Int(saturation * 100))%")
            }
        }
    }

    private func nudge(hue steps: Double = 0, saturation satSteps: Double = 0) {
        hue = min(1, max(0, hue + steps * Self.hueStep))
        saturation = min(1, max(0, saturation + satSteps * Self.saturationStep))
        // Sent once the keys have been still for a moment, so holding an arrow
        // down is one colour command rather than thirty.
        keyCommit?.cancel()
        keyCommit = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            onCommit()
        }
    }
}

extension Int {
    /// `#RRGGBB`, the way the light's own app and every colour picker write it.
    var hexColour: String { String(format: "#%06X", self & 0xFFFFFF) }
}
