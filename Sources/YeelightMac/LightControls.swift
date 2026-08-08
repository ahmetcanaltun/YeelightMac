//
//  LightControls.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// Every control for one device, in a fixed order, filtered two ways.
///
/// Shared by the popover and the main window so the two cannot drift apart. It
/// takes its own `@ObservedObject` rather than reading the controller through
/// the app view model: `LightController` is a nested `ObservableObject`, and a
/// view that only observes `AppViewModel` never hears about the light changing.
///
/// Sections are filtered by what the user wants (`sections`) *and* by what the
/// device can actually do. Capability wins — hiding a control the device would
/// reject is more useful than showing one that silently fails.
struct LightControls: View {

    @ObservedObject var controller: LightController
    /// Daylight tracking outlives a device switch, so it lives on the app's
    /// view model rather than on the controller.
    @EnvironmentObject private var vm: AppViewModel
    @EnvironmentObject private var layout: PanelLayout
    @Environment(\.panelSurface) private var surface

    /// Which sections the caller wants. The window passes everything.
    var sections: Set<ControlSection> = Set(ControlSection.allCases)

    @State private var brightness: Double = 50
    @State private var colorTemp: Double = 4000
    @State private var bgBrightness: Double = 50
    @State private var hue: Double = 0
    @State private var saturation: Double = 1
    /// The main light's own colour, on devices that have one. Separate from the
    /// ambilight's: a bulb has one of these, a light bar the other, and a device
    /// with both would be setting two different lights.
    @State private var mainHue: Double = 0
    @State private var mainSaturation: Double = 1
    @State private var isUserEditing = false

    /// Which section a hand-picked colour goes to. Linked means all of them,
    /// which is where this starts: the first colour someone picks is nearly
    /// always meant for the whole light.
    @State private var segmentsLinked = true
    @State private var segmentZone = 0
    @State private var segmentHue: Double = 0
    @State private var segmentSaturation: Double = 1

    @EnvironmentObject private var presets: PresetStore
    @State private var isNaming = false
    @State private var presetName = ""
    /// The preset being renamed, or `nil` when the field is naming a new one.
    @State private var renaming: Preset?

    var body: some View {
        VStack(spacing: Theme.Space.section) {
            ForEach(arrangedSections) { section in
                if section != arrangedSections.first {
                    Divider().opacity(0.3)
                }
                view(for: section).hideable(section.element)
            }
        }
        .onAppear(perform: syncFromDevice)
        .onChange(of: controller.state.brightness) { _, new in
            guard !isUserEditing else { return }
            brightness = Double(new)
        }
        .onChange(of: controller.state.colorTemperature) { _, new in
            guard !isUserEditing else { return }
            colorTemp = Double(new)
        }
        .onChange(of: controller.state.backgroundBrightness) { _, new in
            guard !isUserEditing else { return }
            bgBrightness = Double(new)
        }
        .onChange(of: controller.state.backgroundRGB) { _, new in
            guard !isUserEditing, let new else { return }
            let hs = ColorConversion.hueSaturation(fromRGB: new)
            hue = hs.hue
            saturation = hs.saturation
        }
        .onChange(of: controller.state.rgb) { _, new in
            guard !isUserEditing, let new else { return }
            let hs = ColorConversion.hueSaturation(fromRGB: new)
            mainHue = hs.hue
            mainSaturation = hs.saturation
        }
    }

    /// Requested sections, minus the ones this device has no hardware for.
    ///
    /// What the *user* turned off is not filtered here — ``Hideable`` does that,
    /// because while the panel is being arranged a hidden section still has to
    /// be on screen to be switched back on. Capability is different: a control
    /// the light would reject has nothing to offer in either mode.
    private var visibleSections: [ControlSection] {
        ControlSection.allCases.filter { section in
            guard sections.contains(section) else { return false }
            switch section {
            case .mainLight, .presets:
                return true
            case .ambilight:
                return controller.hasBackgroundLight
            case .segments:
                // How many sections a light has cannot be asked, only counted,
                // so a device nobody has counted gets no section controls
                // rather than a guessed number — an array of the wrong length
                // is accepted silently and truncated.
                return controller.segmentCount != nil
            case .sleepTimer:
                return controller.supportsSleepTimer
            case .effects, .screenMatch:
                return controller.supportsColorEffects
            case .daylight:
                // Needs somewhere to put a colour temperature: the main light's
                // own, or an ambilight to compute one for.
                return controller.mainSupportsColorTemperature || controller.hasBackgroundLight
            }
        }
    }

    /// What actually goes on screen: capable sections, minus the ones turned off
    /// — except while arranging, when a section that is off still has to be
    /// reachable to be turned back on.
    ///
    /// Filtered here rather than left to ``Hideable`` because the dividers
    /// between sections are drawn by this loop: a section that renders nothing
    /// would still leave its separator behind.
    private var arrangedSections: [ControlSection] {
        visibleSections.filter { layout.shows($0.element, on: surface) }
    }

    /// The device's own colour flows, minus any turned off for this surface.
    private var arrangedDeviceEffects: [DeviceEffect] {
        DeviceEffect.allCases.filter { layout.shows(.deviceEffect($0), on: surface) }
    }

    @ViewBuilder
    private func view(for section: ControlSection) -> some View {
        switch section {
        case .mainLight: mainLightSection
        case .ambilight: ambilightSection
        case .segments: segmentsSection
        case .presets: presetsSection
        case .sleepTimer: sleepTimerSection
        case .effects: effectsSection
        case .screenMatch: AmbientSection(ambient: controller.ambient)
        case .daylight: DaylightSection(tracker: vm.daylight)
        }
    }

    private func syncFromDevice() {
        brightness = Double(controller.state.brightness)
        colorTemp = Double(max(1700, controller.state.colorTemperature))
        bgBrightness = Double(controller.state.backgroundBrightness)
        if let rgb = controller.state.backgroundRGB {
            let hs = ColorConversion.hueSaturation(fromRGB: rgb)
            hue = hs.hue
            saturation = hs.saturation
        }
        if let rgb = controller.state.rgb {
            let hs = ColorConversion.hueSaturation(fromRGB: rgb)
            mainHue = hs.hue
            mainSaturation = hs.saturation
        }
    }

    // MARK: - Sections

    private var mainLightSection: some View {
        VStack(spacing: Theme.Space.large) {
            SectionHeader(title: "DISPLAY LIGHT", isOn: Binding(
                get: { controller.state.isOn },
                set: { controller.setPower($0) }
            ))

            VStack(spacing: Theme.Space.large) {
                // Each block appears only where the device advertises the method
                // behind it. A control the light will reject is worse than no
                // control: it fails silently and looks like a broken app.
                if controller.mainSupportsBrightness {
                    HStack(spacing: Theme.Space.medium) {
                        Image(systemName: "sun.min")
                            .foregroundColor(.secondary)
                            .accessibilityHidden(true)
                        Slider(value: $brightness, in: 1...100, onEditingChanged: { editing in
                            isUserEditing = editing
                            if !editing { controller.setBrightness(Int(brightness)) }
                        })
                        .accessibilityLabel("Brightness")
                        .accessibilityValue("\(Int(brightness))%")
                        Image(systemName: "sun.max")
                            .foregroundColor(.secondary)
                            .accessibilityHidden(true)
                    }
                    .hideable(.mainBrightness)
                }

                if controller.mainSupportsColorTemperature {
                    VStack(spacing: Theme.Space.medium) {
                        HStack(spacing: Theme.Space.medium) {
                            Text("2700K").role(.caption)
                            Slider(value: $colorTemp, in: 1700...6500, onEditingChanged: { editing in
                                isUserEditing = editing
                                if !editing { controller.setColorTemperature(Int(colorTemp)) }
                            })
                            .accessibilityLabel("Color temperature")
                            .accessibilityValue("\(Int(colorTemp)) Kelvin")
                            Text("6500K").role(.caption)
                        }
                        .hideable(.mainColorTemperature)

                        HStack(spacing: Theme.Space.small) {
                            PillButton(label: "Warm", isSelected: Int(colorTemp) == 2700) {
                                colorTemp = 2700; controller.setColorTemperature(2700)
                            }
                            .accessibilityHint("Set color temperature to 2700K")
                            PillButton(label: "Neutral", isSelected: Int(colorTemp) == 4000) {
                                colorTemp = 4000; controller.setColorTemperature(4000)
                            }
                            .accessibilityHint("Set color temperature to 4000K")
                            PillButton(label: "Cool", isSelected: Int(colorTemp) == 6500) {
                                colorTemp = 6500; controller.setColorTemperature(6500)
                            }
                            .accessibilityHint("Set color temperature to 6500K")
                        }
                        .hideable(.mainTemperaturePresets)
                    }
                }

                // A colour bulb has no ambilight, and its picker used to live in
                // that section only — so the one device in this house that can
                // show a colour was the one with no way to choose one.
                if controller.mainSupportsColor {
                    HStack(spacing: Theme.Space.medium) {
                        Text("Colour").role(.caption)
                        Spacer(minLength: 0)
                        ColorSwatch(hue: mainHue, saturation: mainSaturation) {
                            ColorPickerBody(hue: $mainHue, saturation: $mainSaturation) {
                                controller.setColor(hue: mainHue, saturation: mainSaturation)
                            }
                        }
                    }
                    .hideable(.mainColor)
                }
            }
            .padding(.horizontal, Theme.Space.tight)
        }
    }

    private var ambilightSection: some View {
        VStack(spacing: Theme.Space.large) {
            SectionHeader(title: "AMBILIGHT", isOn: Binding(
                get: { controller.state.backgroundIsOn },
                set: { controller.setBackgroundPower($0) }
            ))

            HStack(spacing: Theme.Space.medium) {
                Image(systemName: "sun.min")
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
                Slider(value: $bgBrightness, in: 1...100, onEditingChanged: { editing in
                    isUserEditing = editing
                    if !editing { controller.setBackgroundBrightness(Int(bgBrightness)) }
                })
                .accessibilityLabel("Ambilight brightness")
                .accessibilityValue("\(Int(bgBrightness))%")
                Image(systemName: "sun.max")
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)

                ColorSwatch(hue: hue, saturation: saturation) {
                    ColorPickerBody(hue: $hue, saturation: $saturation) {
                        controller.setBackgroundColor(hue: hue, saturation: saturation)
                    }
                }
            }
            .padding(.horizontal, Theme.Space.tight)
        }
    }

    /// Hand-picked colours, one section at a time.
    ///
    /// The same three colours screen matching and effects write, which is why
    /// picking one here stops them: two things writing `set_segment_rgb` at once
    /// means the slower one is overwritten before anyone sees it.
    private var segmentsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            SectionLabel("SECTIONS")

            HStack(spacing: Theme.Space.small) {
                ForEach(0..<(controller.segmentCount ?? 0), id: \.self) { index in
                    Button { selectSegment(index) } label: {
                        RoundedRectangle(cornerRadius: Theme.Radius.small)
                            .fill(segmentColor(index))
                            .frame(height: 26)
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.small)
                                    .strokeBorder(isSelected(index) ? Color.accentColor
                                                                    : Theme.Stroke.hairline,
                                                  lineWidth: isSelected(index) ? 2 : 1)
                            )
                    }
                    .buttonStyle(PressableButtonStyle())
                    .accessibilityLabel("Section \(index + 1)")
                    .accessibilityAddTraits(isSelected(index) ? .isSelected : [])
                }

                PillButton(label: "All", isSelected: segmentsLinked) {
                    segmentsLinked = true
                }
                .accessibilityHint("Set every section to the same colour")
            }

            HueSlider(hue: $segmentHue, onChanged: applySegmentColor)
                .frame(height: 24)
                .accessibilityLabel("Section hue")
            SaturationSlider(hue: segmentHue,
                             saturation: $segmentSaturation,
                             onChanged: applySegmentColor)
                .frame(height: 24)
                .accessibilityLabel("Section saturation")

            Text("Colouring a section by hand stops screen matching or an effect — all three write the same sections.")
                .role(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .hideable(.segmentsHint)
        }
    }

    private func isSelected(_ index: Int) -> Bool {
        segmentsLinked || segmentZone == index
    }

    /// What section `index` is currently showing, or the unlit fill when nothing
    /// has coloured it yet.
    private func segmentColor(_ index: Int) -> Color {
        let colors = controller.state.segmentColors
        // A single entry means the whole light was set to one colour, so every
        // section is showing it.
        if colors.count == 1 { return Color(packedRGB: colors[0]) }
        guard colors.indices.contains(index) else { return Theme.Fill.strong }
        return Color(packedRGB: colors[index])
    }

    /// Picking a section seeds the sliders from what it is already showing, so
    /// the first drag adjusts that colour rather than jumping to an unrelated one.
    private func selectSegment(_ index: Int) {
        segmentsLinked = false
        segmentZone = index

        let colors = controller.state.segmentColors
        let rgb = colors.count == 1 ? colors.first
                                    : (colors.indices.contains(index) ? colors[index] : nil)
        guard let rgb else { return }
        let hs = ColorConversion.hueSaturation(fromRGB: rgb)
        segmentHue = hs.hue
        segmentSaturation = hs.saturation
    }

    private func applySegmentColor() {
        guard let count = controller.segmentCount else { return }
        let rgb = ColorConversion.rgb(hue: segmentHue, saturation: segmentSaturation)

        var colors = controller.state.segmentColors
        // Anything of the wrong length — empty, or a single streamed colour —
        // is not something to edit one entry of.
        if colors.count != count {
            colors = Array(repeating: colors.first ?? 0xFFFFFF, count: count)
        }

        if segmentsLinked {
            colors = Array(repeating: rgb, count: count)
        } else {
            colors[segmentZone] = rgb
        }
        controller.setSegmentColors(colors)
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            SectionLabel("PRESETS")

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: Theme.Space.medium) {
                ForEach(presets.all) { preset in
                    ScenePill(name: preset.displayName, icon: preset.icon) {
                        apply(preset)
                    }
                    .contextMenu {
                        // Only the user's. Removing a built-in would leave no
                        // way of getting it back.
                        if !preset.isBuiltIn {
                            Button("Rename") { startRenaming(preset) }
                            Button(role: .destructive) { presets.remove(preset) } label: {
                                Text("Delete")
                            }
                        }
                    }
                }

                ScenePill(name: "Save current…", icon: "plus") {
                    presetName = ""
                    renaming = nil
                    isNaming = true
                }
            }

            if isNaming { nameField }
            undoRemoval
        }
        .animation(.easeOut(duration: 0.2), value: presets.lastRemoved)
    }

    /// The way back from a mis-click, for the few seconds anyone would notice
    /// they had made one.
    @ViewBuilder
    private var undoRemoval: some View {
        if let removal = presets.lastRemoved {
            HStack(spacing: Theme.Space.small) {
                // `name`, not `displayName`: only the user's own presets can be
                // deleted, so this is always a string they typed rather than a
                // localization key.
                Text("Deleted \(removal.preset.name)").role(.caption)
                Spacer(minLength: 0)
                Button("Undo") { presets.undoRemove() }
                    .buttonStyle(PressableButtonStyle())
                    .role(.caption, tint: .accentColor)
            }
            .padding(.horizontal, Theme.Space.small)
            .padding(.vertical, Theme.Space.tight)
            .background(Theme.Fill.plain)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
            .transition(.opacity)
            // Long enough to notice and reach, short enough that it is not
            // still sitting there next time the panel is opened.
            .task(id: removal.preset.id) {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                presets.forgetRemoval()
            }
        }
    }

    /// Naming happens in place rather than in a sheet: this panel can be a menu
    /// bar popover, and a modal thrown from one takes the popover with it.
    private var nameField: some View {
        HStack(spacing: Theme.Space.small) {
            TextField("Preset name", text: $presetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitName)
            Button("Save", action: commitName)
                .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel") { isNaming = false }
                .buttonStyle(PressableButtonStyle())
                .role(.caption)
        }
    }

    private func apply(_ preset: Preset) {
        // The sliders take the preset's own values so they do not snap back
        // while the device catches up.
        brightness = Double(preset.main.brightness)
        if let kelvin = preset.main.colorTemperature {
            colorTemp = Double(kelvin)
        }
        if case .scene(let scene) = preset.background {
            bgBrightness = Double(scene.brightness)
        }
        controller.apply(preset)
    }

    private func startRenaming(_ preset: Preset) {
        renaming = preset
        presetName = preset.name
        isNaming = true
    }

    private func commitName() {
        let name = presetName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        if let renaming {
            presets.rename(renaming, to: name)
        } else {
            // Everything the light is doing right now, including the sections —
            // which is the reason this exists rather than a list of four.
            presets.add(Preset.capturing(controller.state,
                                         segmentCount: controller.segmentCount,
                                         name: name))
        }
        isNaming = false
        renaming = nil
        presetName = ""
    }

    /// The device runs the countdown itself, so these survive quitting the app.
    private var sleepTimerSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            SectionLabel("SLEEP TIMER") {
                // A timer set in a previous launch shows up here too: the
                // remaining minutes are read back from the device, not tracked.
                if let ends = controller.sleepTimerEnds {
                    HStack(spacing: Theme.Space.tight) {
                        Image(systemName: "timer")
                        Text(ends, style: .timer).monospacedDigit()
                    }
                    .role(.caption, tint: .accentColor)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Time left on the sleep timer")
                }
            }

            HStack(spacing: Theme.Space.medium) {
                ForEach([15, 30, 60], id: \.self) { minutes in
                    // Interpolating into a LocalizedStringKey keys on "%lld min",
                    // which stays translatable.
                    ScenePill(name: "\(minutes) min", icon: "moon.zzz") {
                        controller.startSleepTimer(minutes: minutes)
                    }
                }
            }
        }
    }

    private var effectsSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            SectionLabel("EFFECTS") {
                if controller.isRunningEffect {
                    Label("Running", systemImage: "waveform")
                        .role(.caption, tint: .accentColor)
                }
            }

            // `AmbientSync` is a nested observable object, so the live effects
            // take it directly rather than reaching through the controller —
            // otherwise the pills never light up.
            if controller.ambient.canRunEffects {
                LiveEffects(ambient: controller.ambient).hideable(.effectsLive)
            }

            VStack(alignment: .leading, spacing: Theme.Space.small) {
                if controller.ambient.canRunEffects {
                    SectionLabel("ON THE LIGHT")
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                          spacing: Theme.Space.medium) {
                    // Filtered rather than hidden in place: an empty cell in a
                    // `LazyVGrid` still takes its slot, so a turned-off effect
                    // would leave a hole in the grid rather than closing it up.
                    ForEach(arrangedDeviceEffects) { effect in
                        ScenePill(name: effect.displayName, icon: effect.icon) {
                            controller.startEffect(effect.flow)
                        }
                        .hideable(.deviceEffect(effect))
                    }
                    // Not hideable: it is the way out of whatever is running.
                    ScenePill(name: "Stop", icon: "stop.circle") {
                        controller.stopEffect()
                    }
                }
                if controller.ambient.canRunEffects {
                    Text("Runs on the light itself, so it keeps going after the app quits — but the whole light is one colour.")
                        .role(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .hideable(.effectsOnTheLight)
        }
    }
}

/// Effects generated here, a colour per section per frame.
///
/// Only shown where they can actually run: they need the quota-free channel,
/// and animating at one frame a second is not a slower effect but a broken one.
/// Where that channel is missing, the device's own colour flows are the whole
/// offer — which is also why both are on screen together.
struct LiveEffects: View {

    @ObservedObject var ambient: AmbientSync

    @EnvironmentObject private var layout: PanelLayout
    @Environment(\.panelSurface) private var surface

    /// See ``LightControls/arrangedDeviceEffects`` for why this filters rather
    /// than letting each cell hide itself.
    private var arrangedPatterns: [SegmentEffect.Pattern] {
        SegmentEffect.Pattern.allCases.filter { layout.shows(.livePattern($0), on: surface) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            SectionLabel("LIVE")

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                      spacing: Theme.Space.medium) {
                ForEach(arrangedPatterns, id: \.self) { pattern in
                    ScenePill(name: pattern.displayName,
                              icon: pattern.icon,
                              isActive: isPlaying(pattern),
                              action: {
                                  // Tapping the playing pattern stops it, so the
                                  // section needs no separate stop button.
                                  if isPlaying(pattern) {
                                      ambient.stop()
                                  } else {
                                      // A pattern comes back the way it was left,
                                      // and arrives at its own defaults only the
                                      // first time: a plasma's minute-long cycle is
                                      // not a comet's, so inheriting the last
                                      // pattern's numbers would look broken — and
                                      // so would throwing away a tuning every time
                                      // the chip is tapped.
                                      ambient.play(EffectSettingsStore.settings(for: pattern))
                                  }
                              }) {
                        // The playing pattern previews with the settings it is
                        // playing at, so moving a knob shows up here as well as
                        // on the wall.
                        EffectPreview(effect: isPlaying(pattern)
                                        ? ambient.effect
                                        : EffectSettingsStore.settings(for: pattern),
                                      zones: zones)
                    }
                    .hideable(.livePattern(pattern))
                }
            }

            knobs.hideable(.effectsKnobs)

            Text(caption)
                .role(.caption, tint: ambient.lastError == nil ? nil : .orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The same two controls for every pattern, which is the point: there is no
    /// right speed for a comet in the abstract, only in a room.
    private var knobs: some View {
        VStack(spacing: Theme.Space.small) {
            HStack(spacing: Theme.Space.small) {
                Text("Palette")
                    .role(.caption)
                    .frame(width: 60, alignment: .leading)
                Spacer()
                Picker("", selection: paletteBinding) {
                    ForEach(Palette.all, id: \.name) { palette in
                        Text(palette.displayName).tag(palette.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 130)
            }

            knob("Speed", value: speedBinding)
            if ambient.effect.pattern.usesIntensity {
                // Named after what it does in this pattern rather than after
                // the variable it sets: one control driving eight different
                // things is a mystery knob if it keeps one name.
                knob(ambient.effect.pattern.intensityLabel, value: intensityBinding)
            }
        }
    }

    private func knob(_ label: LocalizedStringKey, value: Binding<Double>) -> some View {
        HStack(spacing: Theme.Space.small) {
            Text(label)
                .role(.caption)
                .frame(width: 60, alignment: .leading)
            Slider(value: value, in: 0...1)
                .controlSize(.small)
                .accessibilityLabel(label)
        }
    }

    private func isPlaying(_ pattern: SegmentEffect.Pattern) -> Bool {
        ambient.isPlayingEffect && ambient.effect.pattern == pattern
    }

    /// How many sections the previews are drawn with.
    ///
    /// The device's own count where we have it, so a three-section bar previews
    /// as three. `EffectPreview`'s own fallback covers the rest.
    private var zones: Int {
        ProductFacts.segmentCount(of: ambient.device) ?? 3
    }

    // Retuning rather than restarting: the light keeps animating while a slider
    // moves, which is the only way to tell whether the new value is better.
    private var speedBinding: Binding<Double> {
        Binding(get: { ambient.effect.speed },
                set: { var effect = ambient.effect; effect.speed = $0; ambient.retune(effect) })
    }

    private var intensityBinding: Binding<Double> {
        Binding(get: { ambient.effect.intensity },
                set: { var effect = ambient.effect; effect.intensity = $0; ambient.retune(effect) })
    }

    private var paletteBinding: Binding<String> {
        Binding(get: { ambient.effect.palette.name },
                set: { name in
                    guard let palette = Palette.named(name) else { return }
                    var effect = ambient.effect
                    effect.palette = palette
                    ambient.retune(effect)
                })
    }

    private var caption: LocalizedStringKey {
        if let error = ambient.lastError, !ambient.isPlayingEffect {
            // The device's or the system's words, so not a translatable string.
            return LocalizedStringKey(error)
        }
        if case .effect(let zones) = ambient.mode, zones > 1 {
            return "Animating \(zones) sections separately. Stops when the app quits."
        }
        return "Animated from the app, so each section can differ. Stops when the app quits."
    }
}

/// The device-side flows offered in the UI, in the order they are shown.
///
/// A list rather than scattered call sites: which flows exist is a product
/// decision, while `ColorFlow` in the library is the means of expressing one.
enum DeviceEffect: String, CaseIterable, Identifiable {
    case police, rainbow, disco, ocean, candle, sunrise, sunset

    var id: String { rawValue }

    var flow: ColorFlow {
        switch self {
        case .police: return .police
        case .rainbow: return .rainbow
        case .disco: return .disco
        case .ocean: return .ocean
        case .candle: return .candle
        case .sunrise: return .sunrise()
        case .sunset: return .sunset()
        }
    }

    var displayName: LocalizedStringKey {
        switch self {
        case .police: return "Police"
        case .rainbow: return "Rainbow"
        case .disco: return "Disco"
        case .ocean: return "Ocean"
        case .candle: return "Candle"
        case .sunrise: return "Sunrise"
        case .sunset: return "Sunset"
        }
    }

    var icon: String {
        switch self {
        case .police: return "light.beacon.max"
        case .rainbow: return "rainbow"
        case .disco: return "sparkles"
        case .ocean: return "water.waves"
        case .candle: return "flame"
        case .sunrise: return "sunrise"
        case .sunset: return "sunset"
        }
    }
}

extension SegmentEffect.Pattern {
    /// Names and icons live here rather than in `YeelightKit`, which has no
    /// view layer and no localization to draw on.
    var displayName: LocalizedStringKey {
        switch self {
        case .comet: return "Comet"
        case .scanner: return "Scanner"
        case .chase: return "Chase"
        case .alternate: return "Alternate"
        case .twinkle: return "Twinkle"
        case .fire: return "Fire"
        case .plasma: return "Plasma"
        case .breathe: return "Breathe"
        }
    }

    var icon: String {
        switch self {
        case .comet: return "arrow.right.to.line"
        case .scanner: return "arrow.left.arrow.right"
        case .chase: return "ellipsis"
        case .alternate: return "light.beacon.max"
        case .twinkle: return "sparkles"
        case .fire: return "flame"
        case .plasma: return "water.waves"
        case .breathe: return "waveform.path.ecg"
        }
    }

    /// What the intensity control does *here*.
    ///
    /// One slider driving eight different things needs eight names, or it is a
    /// mystery knob. This is the one piece of WLED's model that cannot be
    /// shared: the control is the same, what it means is not.
    var intensityLabel: LocalizedStringKey {
        switch self {
        case .comet, .scanner: return "Trail"
        case .chase: return "Contrast"
        case .alternate: return "Amount"   // unused; the control is hidden
        case .twinkle: return "Density"
        case .fire: return "Sparks"
        case .plasma: return "Spread"
        case .breathe: return "Depth"
        }
    }
}

extension Palette {
    var displayName: LocalizedStringKey {
        switch name {
        case "rainbow": return "Rainbow"
        case "ocean": return "Ocean"
        case "fire": return "Fire"
        case "forest": return "Forest"
        case "sunset": return "Sunset"
        case "ice": return "Ice"
        case "party": return "Party"
        case "police": return "Police"
        default: return LocalizedStringKey(name)
        }
    }
}
