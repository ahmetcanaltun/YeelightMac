//
//  AmbilightPage.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The ambilight, at the size it deserves: the bar drawn large with a chip per
/// section, what drives it, screen matching's own options, and a colour pad.
///
/// Also the page for a colour bulb, whose main light is the colour endpoint:
/// screen matching and effects drive it the same way, there is just no bar to
/// draw and no separate switch.
struct AmbilightPage: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync

    /// Which section a picked colour goes to. Sections start on the first one
    /// rather than all of them: the bar is drawn in sections precisely so they
    /// can differ, and "Sync all" is one press away.
    @State private var selected = 0
    @State private var hue: Double = 0
    @State private var saturation: Double = 1

    var body: some View {
        WindowPageScroll {
            if !hasBackground && !ambient.isSupported {
                ContentUnavailableView("No ambilight",
                                       systemImage: "light.panel",
                                       description: Text("This light has no background light to colour."))
            } else {
                if hasBackground {
                    AmbilightStage(controller: controller, ambient: ambient,
                                   frame: ambient.frame, selected: $selected)
                }
                modeBar
                HStack(alignment: .top, spacing: Theme.Space.medium) {
                    if ambient.isSupported {
                        ScreenMatchCard(ambient: ambient, zones: segmentCount)
                    }
                    colourCard
                }
            }
        }
        .onAppear(perform: seedPicker)
        .onChange(of: selected) { _, _ in seedPicker() }
        .onChange(of: controller.state.segmentColors) { _, _ in seedPicker() }
        .onChange(of: controller.state.backgroundRGB) { _, _ in seedPicker() }
        .onChange(of: controller.state.rgb) { _, _ in seedPicker() }
    }

    // MARK: Mode bar

    /// Flat, because everything in it — the switch, the segmented control,
    /// the slider — is already glass.
    private var modeBar: some View {
        VStack(spacing: Theme.Space.medium) {
            HStack(spacing: Theme.Space.medium) {
                if hasBackground {
                    AmbilightSwitch(controller: controller, ambient: ambient)
                }
                Text(hasBackground ? "Mode" : "Colour source")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: Theme.Space.medium)
                if ambient.isSupported {
                    AmbilightModePicker(controller: controller, ambient: ambient, screenTitle: "Screen match")
                        .fixedSize()
                }
            }
            if hasBackground {
                BrightnessSlider(title: "Ambilight brightness",
                                 deviceValue: controller.state.backgroundBrightness) {
                    controller.setBackgroundBrightness($0, pacing: $1)
                }
            }
        }
        .flatCard(padding: Theme.Space.medium)
    }

    // MARK: Colour

    private var colourCard: some View {
        WindowCard("Hue & Saturation", accessory: {
            CardBadge(text: segmentCount == nil ? "Whole light" : segmentName(selected, of: segmentCount))
        }) {
            HueSaturationPad(hue: $hue, saturation: $saturation, onCommit: applyPicked)
                .frame(height: 150)

            HStack(spacing: Theme.Space.small) {
                ForEach(Self.quickColours, id: \.self) { rgb in
                    Button { apply(rgb) } label: {
                        Circle()
                            .fill(Color(packedRGB: rgb))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(Theme.Stroke.hairline, lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: rgb.hexColour))
                }
                Spacer(minLength: 0)
                if segmentCount != nil {
                    Button("Sync all", action: syncAll)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .fixedSize()
                        .help("Give every section this section's colour")
                }
            }
        }
    }

    /// The approved palette's six: the warm and cool ends a desk light
    /// actually lives at, and three saturated accents.
    static let quickColours = [0xFF844B, 0xFFC25E, 0x5CA8FF, 0xB46CFF, 0x38D9A9, 0xFF5E8A]

    // MARK: Model

    private var hasBackground: Bool { controller.hasBackgroundLight }
    private var segmentCount: Int? { controller.segmentCount }

    /// The colours on the light right now, read at the moment of an edit
    /// rather than observed: the live frame while something streams — the
    /// recorded sections lag it until the stream stops — and the recorded
    /// sections otherwise. Editing one section keeps the others as they are
    /// actually showing, not as they were before screen matching started.
    private var currentSections: [Int] {
        ambient.isRunning && !ambient.previewColors.isEmpty
            ? ambient.previewColors
            : controller.state.segmentColors
    }

    /// What section `index` is showing, or `nil` when nothing has coloured it.
    private func rgb(at index: Int) -> Int? {
        AmbilightStage.rgb(at: index, sections: currentSections,
                           segmentCount: segmentCount, controller: controller)
    }

    /// Seeds the pad from what the selected section already shows, so the
    /// first drag adjusts that colour rather than jumping to an unrelated one.
    private func seedPicker() {
        guard let rgb = rgb(at: selected) else { return }
        let hs = ColorConversion.hueSaturation(fromRGB: rgb)
        hue = hs.hue
        saturation = hs.saturation
    }

    private func applyPicked() {
        apply(ColorConversion.rgb(hue: hue, saturation: saturation))
    }

    /// Picking a colour by hand stops screen matching or an effect: all three
    /// write the same sections, and the slower one would be overwritten.
    private func apply(_ rgb: Int) {
        guard let count = segmentCount else {
            if hasBackground {
                controller.setBackgroundColor(rgb: rgb)
            } else {
                if ambient.isRunning { ambient.stop() }
                controller.setColor(rgb: rgb)
            }
            return
        }
        var colors = currentColours(count: count)
        colors[min(selected, count - 1)] = rgb
        controller.setSegmentColors(colors)
    }

    private func syncAll() {
        guard let count = segmentCount, let rgb = rgb(at: selected) else { return }
        controller.setSegmentColors(Array(repeating: rgb, count: count))
    }

    /// Anything of the wrong length — empty, or a single streamed colour — is
    /// not something to edit one entry of.
    private func currentColours(count: Int) -> [Int] {
        let colors = currentSections
        if colors.count == count { return colors }
        return Array(repeating: colors.first ?? controller.state.backgroundRGB ?? 0xFFFFFF,
                     count: count)
    }
}

/// The name of section `index` on a light with `count` of them.
private func segmentName(_ index: Int, of count: Int?) -> LocalizedStringKey {
    if count == 3 {
        return ["Left", "Center", "Right"][index]
    }
    return "Section \(index + 1)"
}

/// The bar as it is, on a dark ground so its colours read true. Content, not a
/// control surface, so it is not glass.
///
/// Its own view so that it alone observes the preview frames: while screen
/// matching or an effect streams, the bar follows the wall, and nothing else
/// on the page is rebuilt for it.
private struct AmbilightStage: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync
    @ObservedObject var frame: PreviewFrame
    @Binding var selected: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            HStack {
                Text(segmentCount == nil ? "Rear light" : "Rear light — select a segment to edit")
                Spacer(minLength: 0)
                if ambient.isRunning {
                    Text(ambient.isMatchingScreen ? "Following the screen" : "Playing an effect")
                } else if segmentCount != nil {
                    Text("\(Text(segmentName(selected, of: segmentCount))) selected")
                }
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.6))

            HStack(spacing: 6) {
                ForEach(0..<zoneCount, id: \.self) { index in
                    Button { selected = index } label: {
                        Capsule()
                            .fill(colour(at: index))
                            .frame(height: 18)
                            .shadow(color: colour(at: index).opacity(lit ? 0.7 : 0), radius: 10)
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(isSelected(index) ? 0.95 : 0),
                                                       lineWidth: 2)
                                    .padding(-3)
                            )
                            .opacity(lit ? 1 : 0.35)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(segmentName(index, of: segmentCount)))
                    .accessibilityAddTraits(isSelected(index) ? .isSelected : [])
                }
            }
            .padding(.vertical, Theme.Space.tight)

            if let count = segmentCount {
                HStack(spacing: Theme.Space.small) {
                    ForEach(0..<count, id: \.self) { index in
                        Button { selected = index } label: {
                            HStack(spacing: Theme.Space.small) {
                                Circle().fill(colour(at: index)).frame(width: 14, height: 14)
                                Text(segmentName(index, of: count)).font(.callout.weight(.medium))
                                Spacer(minLength: 0)
                                Text(verbatim: rgb(at: index)?.hexColour ?? "—")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .glassButton(prominent: false)
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.group)
                                .strokeBorder(Color.white.opacity(isSelected(index) ? 0.5 : 0), lineWidth: 1)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.group)
                .fill(Color.black.opacity(0.55))
                // The wall wash: the bar's own colours, faintly, behind it.
                // A gradient rather than a blur — a blur is the one thing the
                // GPU cannot composite cheaply, and this redraws with every
                // streamed frame.
                .overlay(
                    Rectangle()
                        .fill(LinearGradient(colors: (0..<zoneCount).map { colour(at: $0) },
                                             startPoint: .leading, endPoint: .trailing))
                        .opacity(lit ? 0.22 : 0.05)
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.group))
        )
        .environment(\.colorScheme, .dark)
    }

    private var segmentCount: Int? { controller.segmentCount }
    private var zoneCount: Int { segmentCount ?? 1 }
    private var lit: Bool { controller.state.backgroundIsOn }

    /// The live frame while something streams, the recorded sections otherwise.
    private var sections: [Int] {
        ambient.isRunning && !frame.colors.isEmpty ? frame.colors : controller.state.segmentColors
    }

    private func isSelected(_ index: Int) -> Bool {
        segmentCount != nil && index == selected
    }

    private func rgb(at index: Int) -> Int? {
        Self.rgb(at: index, sections: sections, segmentCount: segmentCount, controller: controller)
    }

    private func colour(at index: Int) -> Color {
        rgb(at: index).map(Color.init(packedRGB:)) ?? Theme.Fill.strong
    }

    /// What section `index` is showing, given the light's sections, or `nil`
    /// when nothing has coloured it. Shared with the page, which reads it at
    /// the moment of an edit.
    @MainActor
    static func rgb(at index: Int, sections: [Int], segmentCount: Int?,
                    controller: LightController) -> Int? {
        guard controller.hasBackgroundLight else { return controller.state.rgb }
        if segmentCount == nil || sections.isEmpty {
            return sections.first ?? controller.state.backgroundRGB
        }
        // A single entry means the whole light was set to one colour.
        if sections.count == 1 { return sections[0] }
        return sections.indices.contains(index) ? sections[index] : nil
    }
}

/// Screen matching's options and what it is doing.
///
/// The taste knobs are global settings, shown whether or not matching is on:
/// a run in progress picks a change up on its next frame, so the light is the
/// preview.
private struct ScreenMatchCard: View {
    @ObservedObject var ambient: AmbientSync
    let zones: Int?
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        WindowCard("Screen Match", accessory: {
            if ambient.isMatchingScreen {
                CardBadge(text: "Live", live: true)
            }
        }) {
            if ambient.needsScreenRecording {
                PermissionCard(
                    title: "Screen Recording is off",
                    message: "Matching the light to your screen means reading what is on it, which macOS only allows with permission. Grant it in Privacy & Security, then switch this back on.",
                    settings: PermissionCard.Pane.screenRecording,
                    alternative: "Effects need no permission at all — they are generated here or run on the light itself.")
            }

            tasteSlider("Saturation",
                        value: $settings.screenMatchSaturation,
                        range: ScreenColorMath.saturationRange,
                        shown: "\(Int((settings.screenMatchSaturation * 100).rounded()))%",
                        gradient: LinearGradient(colors: [.gray, .orange, .pink],
                                                 startPoint: .leading, endPoint: .trailing))

            tasteSlider("Brightness curve",
                        value: $settings.screenMatchGamma,
                        range: ScreenColorMath.gammaRange,
                        shown: settings.screenMatchGamma.formatted(.number.precision(.fractionLength(1))),
                        gradient: LinearGradient(colors: [.white.opacity(0.9), .black.opacity(0.6)],
                                                 startPoint: .leading, endPoint: .trailing))

            Text(status)
                .font(.caption)
                .foregroundStyle(ambient.lastError == nil ? AnyShapeStyle(.secondary)
                                                          : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            HStack {
                Text("Top half of the main display")
                Spacer(minLength: 0)
                if let zones {
                    Text("\(zones)-zone capture")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func tasteSlider(_ title: LocalizedStringKey,
                             value: Binding<Double>,
                             range: ClosedRange<Double>,
                             shown: String,
                             gradient: LinearGradient) -> some View {
        VStack(spacing: 6) {
            SliderHeader(title: title, value: shown)
            GradientSlider(value: value, range: range,
                           step: (range.upperBound - range.lowerBound) / 20,
                           gradient: gradient)
                .accessibilityLabel(title)
                .accessibilityValue(Text(verbatim: shown))
        }
    }

    private var status: LocalizedStringKey {
        if let error = ambient.lastError {
            // The device's or the system's words, so not a translatable string.
            return LocalizedStringKey(error)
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
        case .effect, nil:
            return "Matches the light to the average colour of your screen."
        }
    }
}
