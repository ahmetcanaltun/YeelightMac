//
//  LightControls.swift
//  YeelightMac
//
//  The window's pages: everything the popover does not have room for.
//

import SwiftUI
import YeelightKit

// MARK: - Cards

/// A titled glass card on a window page, with room for a status on the right.
struct WindowCard<Accessory: View, Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            HStack(spacing: Theme.Space.small) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                accessory()
            }
            content()
        }
        // Flat, because what is inside is glass: buttons, chips, the system
        // sliders. One glass layer per group.
        .flatCard()
    }
}

extension WindowCard where Accessory == EmptyView {
    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, accessory: { EmptyView() }, content: content)
    }
}

extension WindowCard {
    init(_ title: LocalizedStringKey,
         @ViewBuilder accessory: @escaping () -> Accessory,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, accessory: accessory, content: content)
    }
}

/// The small grey note on a card's top-right: "Live", "Left segment".
struct CardBadge: View {
    let text: LocalizedStringKey
    var live = false

    var body: some View {
        HStack(spacing: 5) {
            if live {
                Circle().fill(Theme.amber).frame(width: 6, height: 6)
            }
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// The star on a scene or effect that puts it in the popover's favourites.
struct FavouriteStar: View {
    let element: PanelElement
    @EnvironmentObject private var layout: PanelLayout

    var body: some View {
        let starred = layout.isFavourite(element)
        Button { layout.toggle(element) } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .font(.caption)
                .foregroundStyle(starred ? Theme.amber : .secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(starred ? "Remove from the menu bar" : "Show in the menu bar")
        .accessibilityLabel(starred ? "Remove from the menu bar" : "Show in the menu bar")
    }
}

/// A page's scrolling column.
struct WindowPageScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            GlassEffectContainer {
                VStack(alignment: .leading, spacing: Theme.Space.medium) {
                    content()
                }
                .padding(Theme.Space.large)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Light

/// The main light, the time of day, and the sleep timer.
struct LightPage: View {
    @ObservedObject var controller: LightController
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        WindowPageScroll {
            WindowCard("Main light", accessory: {
                Toggle("Main light", isOn: Binding(
                    get: { controller.state.isOn },
                    set: { controller.setPower($0) }))
                    .toggleStyle(.switch)
                    .tint(Theme.amber)
                    .labelsHidden()
            }) {
                VStack(spacing: Theme.Space.large) {
                    if controller.mainSupportsBrightness {
                        BrightnessSlider(title: "Brightness",
                                         deviceValue: controller.state.brightness) {
                            controller.setBrightness($0, pacing: $1)
                        }
                    }
                    if controller.mainSupportsColorTemperature {
                        TemperatureSlider(deviceKelvin: controller.state.colorTemperature) {
                            controller.setColorTemperature($0, pacing: $1)
                        }
                        temperaturePresets
                    }
                    if controller.mainSupportsColor {
                        MainColourPicker(controller: controller)
                    }
                }
            }

            // Needs somewhere to put a colour temperature: the main light's
            // own, or an ambilight to compute one for.
            if controller.mainSupportsColorTemperature || controller.hasBackgroundLight {
                DaylightSection(tracker: vm.daylight).flatCard()
            }

            if controller.supportsSleepTimer {
                SleepTimerCard(controller: controller)
            }
        }
    }

    private var temperaturePresets: some View {
        HStack(spacing: Theme.Space.small) {
            temperatureButton("Warm", kelvin: 2700)
            temperatureButton("Neutral", kelvin: 4000)
            temperatureButton("Cool", kelvin: 6500)
        }
    }

    private func temperatureButton(_ title: LocalizedStringKey, kelvin: Int) -> some View {
        Button { controller.setColorTemperature(kelvin) } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .glassButton(prominent: controller.state.colorTemperature == kelvin)
        .accessibilityHint("Set color temperature to \(kelvin)K")
    }
}

/// A colour bulb's own colour, on the pad the ambilight uses.
private struct MainColourPicker: View {
    @ObservedObject var controller: LightController
    @State private var hue: Double = 0
    @State private var saturation: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SliderHeader(title: "Colour", value: controller.state.rgb?.hexColour ?? "")
            HueSaturationPad(hue: $hue, saturation: $saturation) {
                controller.setColor(hue: hue, saturation: saturation)
            }
            .frame(height: 120)
        }
        .onAppear(perform: sync)
        .onChange(of: controller.state.rgb) { _, _ in sync() }
    }

    private func sync() {
        guard let rgb = controller.state.rgb else { return }
        let hs = ColorConversion.hueSaturation(fromRGB: rgb)
        hue = hs.hue
        saturation = hs.saturation
    }
}

/// The device runs the countdown itself, so these survive quitting the app.
private struct SleepTimerCard: View {
    @ObservedObject var controller: LightController

    var body: some View {
        WindowCard("Sleep Timer", accessory: {
            // A timer set in a previous launch shows up here too: the
            // remaining minutes are read back from the device, not tracked.
            if let ends = controller.sleepTimerEnds {
                HStack(spacing: Theme.Space.tight) {
                    Image(systemName: "timer")
                    Text(ends, style: .timer).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(Theme.amber)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Time left on the sleep timer")
            }
        }) {
            HStack(spacing: Theme.Space.small) {
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button { controller.startSleepTimer(minutes: minutes) } label: {
                        Label("\(minutes) min", systemImage: "moon.zzz")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }
}

// MARK: - Scenes

/// Presets: the built-in four and whatever has been saved, each one press.
struct ScenesPage: View {
    @ObservedObject var controller: LightController
    @EnvironmentObject private var presets: PresetStore
    @EnvironmentObject private var ledger: EffectLedger

    @State private var isNaming = false
    @State private var presetName = ""
    /// The preset being renamed, or `nil` when the field is naming a new one.
    @State private var renaming: Preset?

    private let columns = [GridItem(.flexible(), spacing: Theme.Space.medium),
                           GridItem(.flexible(), spacing: Theme.Space.medium)]

    var body: some View {
        WindowPageScroll {
            LazyVGrid(columns: columns, spacing: Theme.Space.medium) {
                ForEach(presets.all) { preset in
                    SceneCard(preset: preset,
                              isActive: LightActions.isShowing(preset, on: controller)) {
                        LightActions.apply(preset, on: controller, ledger: ledger)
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

                Button {
                    presetName = ""
                    renaming = nil
                    isNaming = true
                } label: {
                    Label("Save current…", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.glass)
            }

            if isNaming { nameField }
            undoRemoval

            Text("Starred scenes and effects fill the menu bar's four favourite slots, in this order.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
                // deleted, so this is always a string they typed.
                Text("Deleted \(removal.preset.name)").font(.caption)
                Spacer(minLength: 0)
                Button("Undo") { presets.undoRemove() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .flatCard(padding: Theme.Space.small)
            .transition(.opacity)
            .task(id: removal.preset.id) {
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                presets.forgetRemoval()
            }
        }
    }

    private var nameField: some View {
        HStack(spacing: Theme.Space.small) {
            TextField("Preset name", text: $presetName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitName)
            Button("Save", action: commitName)
                .buttonStyle(.glassProminent)
                .tint(Theme.amber)
                .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel") { isNaming = false }
                .buttonStyle(.glass)
        }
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
            // Everything the light is doing right now, including the sections.
            presets.add(Preset.capturing(controller.state,
                                         segmentCount: controller.segmentCount,
                                         name: name))
        }
        isNaming = false
        renaming = nil
        presetName = ""
    }
}

/// One preset: what it looks like, what it is called, what it sets.
private struct SceneCard: View {
    let preset: Preset
    let isActive: Bool
    let action: () -> Void

    /// The card is one piece of glass holding two controls — applying the
    /// preset and starring it — rather than a glass button with a star laid
    /// over it: content overlaid on a glass button inside a glass container is
    /// drawn into the glass and came out as a smeared double image.
    var body: some View {
        HStack(spacing: Theme.Space.small) {
            Button(action: action) {
                HStack(spacing: Theme.Space.medium) {
                    RoundedRectangle(cornerRadius: Theme.Radius.medium)
                        .fill(LinearGradient(colors: swatch, startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                        .frame(width: 34, height: 34)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        preset.displayName.font(.system(size: 13, weight: .semibold))
                        Text(verbatim: preset.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])

            FavouriteStar(element: .preset(preset))
        }
        .padding(Theme.Space.small)
        .glassEffect(isActive ? .regular.tint(Theme.amber.opacity(0.55)).interactive()
                              : .regular.interactive(),
                     in: .rect(cornerRadius: Theme.Radius.group))
    }

    /// The main light's white and the ambilight's colour, which is the whole
    /// of what a preset changes.
    private var swatch: [Color] {
        let white = Color(packedRGB: ColorConversion.rgb(kelvin: preset.main.colorTemperature ?? 4000))
        if let segments = preset.segments, !segments.isEmpty {
            return segments.map(Color.init(packedRGB:))
        }
        if case .scene(.color(let rgb, _)) = preset.background {
            return [white, Color(packedRGB: rgb)]
        }
        return [white, white.opacity(0.6)]
    }
}

// MARK: - Effects

/// The app's live patterns and the light's own colour flows.
struct EffectsPage: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync

    @EnvironmentObject private var ledger: EffectLedger

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.medium)]

    var body: some View {
        WindowPageScroll {
            if !controller.supportsColorEffects {
                ContentUnavailableView("No colour on this light",
                                       systemImage: "sparkles",
                                       description: Text("Effects need a light that can show a colour."))
            } else {
                if ambient.canRunEffects {
                    WindowCard("Live", accessory: {
                        if ambient.isPlayingEffect {
                            CardBadge(text: "Playing", live: true)
                        }
                    }) {
                        LiveEffects(ambient: ambient)
                    }
                }

                WindowCard("On the light", accessory: {
                    if controller.isRunningEffect {
                        CardBadge(text: "Running", live: true)
                    }
                }) {
                    LazyVGrid(columns: columns, spacing: Theme.Space.medium) {
                        ForEach(DeviceEffect.allCases) { effect in
                            let playing = LightActions.isPlaying(effect, on: controller, ledger: ledger)
                            // Pressing the running flow stops it, as its
                            // favourite chip in the popover does.
                            Button {
                                LightActions.toggle(effect, on: controller, ledger: ledger)
                            } label: {
                                Label(effect.displayName, systemImage: effect.icon)
                                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            }
                            .glassButton(prominent: playing)
                            .overlay(alignment: .trailing) {
                                FavouriteStar(element: .deviceEffect(effect))
                                    .padding(.trailing, Theme.Space.tight)
                            }
                        }
                        // Not starrable: it is the way out of whatever is running.
                        Button { LightActions.stopFlow(on: controller, ledger: ledger) } label: {
                            Label("Stop", systemImage: "stop.circle")
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        }
                        .buttonStyle(.glass)
                    }
                    Text("Runs on the light itself, so it keeps going after the app quits — but the whole light is one colour.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .forgetsEndedFlows(of: controller, in: ledger)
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

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: Theme.Space.medium)]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            LazyVGrid(columns: columns, spacing: Theme.Space.medium) {
                ForEach(SegmentEffect.Pattern.allCases, id: \.self) { pattern in
                    Button {
                        // Tapping the playing pattern stops it, so the
                        // section needs no separate stop button.
                        LightActions.toggle(pattern, on: ambient)
                    } label: {
                        VStack(alignment: .leading, spacing: Theme.Space.small) {
                            Label(pattern.displayName, systemImage: pattern.icon)
                                .padding(.trailing, 22)
                            // The playing pattern previews with the settings it
                            // is playing at, so moving a knob shows up here as
                            // well as on the wall.
                            EffectPreview(effect: isPlaying(pattern)
                                            ? ambient.effect
                                            : EffectSettingsStore.settings(for: pattern),
                                          zones: zones)
                        }
                        .padding(.vertical, Theme.Space.tight)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .glassButton(prominent: isPlaying(pattern))
                    .accessibilityAddTraits(isPlaying(pattern) ? .isSelected : [])
                    .overlay(alignment: .topTrailing) {
                        FavouriteStar(element: .livePattern(pattern)).padding(Theme.Space.tight)
                    }
                }
            }

            knobs

            Text(caption)
                .font(.caption)
                .foregroundStyle(ambient.lastError == nil ? AnyShapeStyle(.secondary)
                                                          : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The same controls for every pattern, which is the point: there is no
    /// right speed for a comet in the abstract, only in a room.
    private var knobs: some View {
        VStack(spacing: Theme.Space.small) {
            HStack(spacing: Theme.Space.small) {
                Text("Palette")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                Picker("Palette", selection: paletteBinding) {
                    ForEach(Palette.all, id: \.name) { palette in
                        Text(palette.displayName).tag(palette.name)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                Spacer(minLength: 0)
            }

            knob("Speed", value: speedBinding)
            if ambient.effect.pattern.usesIntensity {
                // Named after what it does in this pattern rather than after
                // the variable it sets.
                knob(ambient.effect.pattern.intensityLabel, value: intensityBinding)
            }
        }
    }

    private func knob(_ label: LocalizedStringKey, value: Binding<Double>) -> some View {
        HStack(spacing: Theme.Space.small) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Slider(value: value, in: 0...1)
                .tint(Theme.amber)
                .controlSize(.small)
                .accessibilityLabel(label)
        }
    }

    private func isPlaying(_ pattern: SegmentEffect.Pattern) -> Bool {
        LightActions.isPlaying(pattern, on: ambient)
    }

    /// How many sections the previews are drawn with: the device's own count
    /// where we have it, so a three-section bar previews as three.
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
