//
//  Popover.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The menu bar popover: the light, the two sliders, the ambilight, four
/// favourites, and the way into the window. Nothing else.
///
/// This used to be the same 380pt panel as the window, with tabs and
/// sub-pages, which made it both crowded and several clicks deep for things
/// done every day. Now everything that is not one press or one drag lives in
/// the window, and this only ever shows one screen.
///
/// No background of its own: on macOS 26 the system draws the menu bar
/// window's glass, and a material under the content fought it. The groups
/// inside are glass shapes in one container, so neighbouring ones are lit as
/// one surface.
struct PopoverView: View {
    static let width: CGFloat = 320

    @EnvironmentObject private var vm: AppViewModel
    @EnvironmentObject private var router: WindowRouter
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        GlassEffectContainer {
            VStack(spacing: 10) {
                if let controller = vm.controller {
                    // Rebuild cleanly on device switch rather than animating
                    // one light's state into another's.
                    PopoverLight(controller: controller, ambient: controller.ambient,
                                 openWindow: open)
                        .id(controller.device.id)
                } else if !vm.devices.isEmpty {
                    // Lights are known but none is connected — "Connect on
                    // launch" is off, or the last one was removed. That is a
                    // choice to make, not a search to wait for.
                    PopoverDeviceRow(controller: nil)
                    ChooseLightLine()
                } else {
                    PopoverDeviceRow(controller: nil)
                    NoLightLine(openWindow: open)
                }

                footer
            }
            .padding(12)
        }
        .frame(width: Self.width)
        .onDisappear(perform: popoverClosed)
    }

    private var footer: some View {
        HStack(spacing: Theme.Space.small) {
            Spacer(minLength: 0)
            Button { open(nil) } label: {
                Image(systemName: "macwindow")
            }
            .buttonStyle(.glass)
            .help("Open YeelightMac…")
            .accessibilityLabel("Open YeelightMac…")

            Button { open(.settings) } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Settings")
        }
        .padding(.top, Theme.Space.small)
        .overlay(alignment: .top) { Divider() }
    }

    /// Opens the window, optionally on a particular page.
    private func open(_ page: WindowPage?) {
        if let page { router.page = page }
        NSApp.activate()
        openWindow(id: MainWindow.id)
    }

    /// Only ours are stopped. A colour flow was handed to the device and is no
    /// longer the app's to end — it survives quitting, which is the reason it
    /// was handed over. And not while the window is open: that is a panel
    /// still showing the effect.
    private func popoverClosed() {
        guard !settings.keepEffectsWhenPanelCloses,
              !router.windowIsOpen,
              let ambient = vm.controller?.ambient,
              ambient.isPlayingEffect else { return }
        ambient.stop()
    }
}

// MARK: - The light

/// Everything below the footer, for one device.
///
/// Takes the controller and its ambient sync as `@ObservedObject`s: both are
/// nested in `AppViewModel`, and a view observing only the view model would
/// show whatever was true the last time *it* changed.
private struct PopoverLight: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync
    let openWindow: (WindowPage?) -> Void

    var body: some View {
        VStack(spacing: 10) {
            PopoverDeviceRow(controller: controller)

            if controller.status == .connected && controller.stateLoaded {
                LightLine(controller: controller, frame: ambient.frame)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)

                if let error = controller.lastError {
                    ErrorBanner(message: error)
                        .transition(.opacity)
                }

                if hasMainControls {
                    mainLight.glassGroup()
                }

                // Screen matching and effects drive whichever endpoint
                // carries colour, so a colour bulb gets this group too — as
                // its own colour source rather than as an ambilight.
                if controller.hasBackgroundLight || ambient.isSupported {
                    AmbilightGroup(controller: controller, ambient: ambient,
                                   openWindow: openWindow)
                        .glassGroup()
                }

                FavouritesRow(controller: controller, ambient: ambient)
            } else {
                ConnectionLine(controller: controller)
            }
        }
        .animation(.easeOut(duration: 0.2), value: controller.lastError)
    }

    private var hasMainControls: Bool {
        controller.mainSupportsBrightness || controller.mainSupportsColorTemperature
            || controller.mainSupportsColor
    }

    /// Each control appears only where the device advertises the method behind
    /// it: one the light would reject fails silently and looks like a bug.
    private var mainLight: some View {
        VStack(spacing: 11) {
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
            }
            if controller.mainSupportsColor {
                MainColourRow(controller: controller)
            }
        }
    }
}

/// A colour bulb's own colour: a swatch that opens the picker.
private struct MainColourRow: View {
    @ObservedObject var controller: LightController
    @State private var hue: Double = 0
    @State private var saturation: Double = 1

    var body: some View {
        HStack {
            Text("Colour")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            ColorSwatch(hue: hue, saturation: saturation) {
                ColorPickerBody(hue: $hue, saturation: $saturation) {
                    controller.setColor(hue: hue, saturation: saturation)
                }
            }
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

// MARK: - Device row

/// Which light, whether it is answering, and its power.
///
/// The name is the device menu — switching lights is a popover action, since
/// a desk with two of them switches between them daily.
private struct PopoverDeviceRow: View {
    /// `nil` before any light has answered.
    let controller: LightController?

    var body: some View {
        if let controller {
            ConnectedDeviceRow(controller: controller)
        } else {
            NoDeviceRow()
        }
    }
}

private struct ConnectedDeviceRow: View {
    @ObservedObject var controller: LightController
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        HStack(spacing: 10) {
            DeviceGlyph(icon: controller.device.deviceIcon)

            VStack(alignment: .leading, spacing: 2) {
                DeviceMenu(controller: controller, devices: vm.devices, onSelect: vm.select)
                HStack(spacing: 5) {
                    StatusDot(status: controller.status)
                        .frame(width: 6, height: 6)
                    Text(verbatim: controller.status.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // Something driving the light from the app has to be
                    // visible from the one screen everyone sees.
                    DaylightIndicator(tracker: vm.daylight)
                }
                .accessibilityElement(children: .combine)
            }

            Spacer(minLength: 0)

            PowerButton(isOn: controller.state.isOn) {
                controller.setPower(!controller.state.isOn)
            }
            .disabled(!(controller.status == .connected && controller.stateLoaded))
        }
    }
}

private struct NoDeviceRow: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        HStack(spacing: 10) {
            DeviceGlyph(icon: Image(systemName: "lightbulb.slash"))
            VStack(alignment: .leading, spacing: 2) {
                Text("No light").font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 5) {
                    StatusDot(status: vm.isSearching && vm.devices.isEmpty ? .connecting : .disconnected)
                        .frame(width: 6, height: 6)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            PowerButton(isOn: false) {}
                .disabled(true)
        }
    }

    private var status: LocalizedStringKey {
        if !vm.devices.isEmpty { return "None selected" }
        return vm.isSearching ? "Searching…" : "No lights found"
    }
}

/// The device picker: the light's name with a chevron.
private struct DeviceMenu: View {
    @ObservedObject var controller: LightController
    let devices: [YeelightDevice]
    let onSelect: (YeelightDevice) -> Void

    var body: some View {
        Menu {
            ForEach(devices) { device in
                Button { onSelect(device) } label: {
                    if device.id == controller.device.id {
                        Label(device.title, systemImage: "checkmark")
                    } else {
                        Label { Text(verbatim: device.title) } icon: { device.deviceIcon }
                    }
                }
            }
        } label: {
            HStack(spacing: Theme.Space.tight) {
                Text(verbatim: controller.device.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Select device")
        .accessibilityValue(Text(verbatim: controller.device.title))
    }
}

/// A sun beside the status while the day is driving the light — and only then.
struct DaylightIndicator: View {
    @ObservedObject var tracker: DaylightTracker

    var body: some View {
        if tracker.activity == .tracking {
            Image(systemName: "sun.horizon.fill")
                .font(.caption)
                .foregroundStyle(Theme.amber)
                .accessibilityLabel("Following the time of day")
        }
    }
}

// MARK: - Not ready

/// One line saying why there are no controls yet, and the one thing to do
/// about it. The device row stays above it, so the popover never turns into a
/// spinner with nothing else to hold on to.
private struct ConnectionLine: View {
    @ObservedObject var controller: LightController

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            switch controller.status {
            case .error, .disconnected:
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(verbatim: controller.lastError ?? String(localized: "Not connected"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("Retry") { controller.connect() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            case .connected:
                ProgressView().controlSize(.small)
                Text("Loading state…").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Refresh") { controller.refreshState() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            case .connecting:
                ProgressView().controlSize(.small)
                Text("Connecting…").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            case .reconnecting:
                ProgressView().controlSize(.small)
                Text("Connection dropped. Reconnecting…").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .flatCard(padding: 10)
    }
}

/// Lights are known, none is connected: offer them.
private struct ChooseLightLine: View {
    @EnvironmentObject private var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            Text("Choose a light to control.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(vm.devices) { device in
                Button { vm.select(device) } label: {
                    Label {
                        Text(verbatim: device.title)
                    } icon: {
                        device.deviceIcon
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.glass)
            }
        }
        .flatCard(padding: 10)
    }
}

/// Before any light has answered.
private struct NoLightLine: View {
    @EnvironmentObject private var vm: AppViewModel
    let openWindow: (WindowPage?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            // Three empty sweeps in a row. An empty network looks identical,
            // so this asks rather than accuses.
            Text(vm.mayBeBlockedFromLocalNetwork
                 ? "Nothing has answered. If your lights are on, macOS may be blocking Local Network access."
                 : "Lights appear here as they answer discovery.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Theme.Space.small) {
                Button("Search again") { vm.rescan() }
                if vm.mayBeBlockedFromLocalNetwork, let pane = PermissionCard.Pane.localNetwork {
                    Button("Allow…") { NSWorkspace.shared.open(pane) }
                }
                Spacer(minLength: 0)
                Button("Add by IP…") { openWindow(.devices) }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .flatCard(padding: 10)
    }
}

// MARK: - Ambilight

/// What is colouring the ambilight: colours set by hand, the screen, or one of
/// the app's effects. The three are one `AmbientSync` state, read and set
/// through here so the popover and the window cannot disagree about it.
enum AmbilightMode: Hashable {
    case colour, screen, effect

    @MainActor
    init(_ ambient: AmbientSync) {
        if ambient.isMatchingScreen {
            self = .screen
        } else if ambient.isPlayingEffect {
            self = .effect
        } else {
            self = .colour
        }
    }

    /// Hand-set colours are what is left when nothing streams, so choosing
    /// them is stopping whatever does. The light keeps the last frame.
    @MainActor
    func apply(to ambient: AmbientSync) {
        switch self {
        case .colour: if ambient.isRunning { ambient.stop() }
        case .screen: ambient.start(.screen)
        case .effect: ambient.play(ambient.effect)
        }
    }
}

/// The ambilight's switch, what it is doing, and the three-way choice of
/// what drives it.
///
/// On a light with no ambilight but a colour main light — a bulb — the same
/// group drives the bulb itself: screen matching and effects go to whichever
/// endpoint carries colour. There is then no separate switch to show.
struct AmbilightGroup: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync
    let openWindow: (WindowPage?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: Theme.Space.small) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(controller.hasBackgroundLight ? "Ambilight" : "Colour source")
                        .font(.system(size: 13, weight: .semibold))
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if controller.hasBackgroundLight {
                    AmbilightSwitch(controller: controller, ambient: ambient)
                }
            }

            if ambient.isSupported {
                AmbilightModePicker(controller: controller, ambient: ambient, screenTitle: "Screen")
            }

            problem
        }
    }

    /// Screen matching fails out of sight — macOS refuses the capture, or the
    /// channel drops — so the reason is said here, with the way to the page
    /// that can do something about it.
    @ViewBuilder
    private var problem: some View {
        if ambient.needsScreenRecording {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.small) {
                Image(systemName: "hand.raised").foregroundStyle(.orange)
                Text("Screen Recording is off").font(.caption)
                Spacer(minLength: 0)
                // Borderless: a glass button inside this glass group would be
                // glass on glass.
                Button("Fix…") { openWindow(.ambilight) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.amber)
                    .font(.caption.weight(.semibold))
            }
        } else if let error = ambient.lastError {
            Text(verbatim: error)
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var caption: LocalizedStringKey {
        switch AmbilightMode(ambient) {
        case .screen: return "Matching your screen"
        case .effect: return "Playing an effect"
        case .colour:
            guard controller.hasBackgroundLight else { return "Your colours" }
            return controller.state.backgroundIsOn ? "Your colours" : "Off"
        }
    }
}

/// The ambilight's power. Switching it off also ends whatever was streaming
/// to it, or the stream would switch it straight back on.
struct AmbilightSwitch: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync

    var body: some View {
        Toggle("Ambilight", isOn: Binding(
            get: { controller.state.backgroundIsOn },
            set: { on in
                if !on, ambient.isRunning { ambient.stop() }
                controller.setBackgroundPower(on)
            }))
            .toggleStyle(.switch)
            .tint(Theme.amber)
            .labelsHidden()
    }
}

/// Colour | Screen | Effect. Effect is left out where the light has no
/// quota-free channel: one frame a second is not a slower effect but a broken
/// one, and the light's own flows live on the window's Effects page.
struct AmbilightModePicker: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync
    var screenTitle: LocalizedStringKey
    @State private var pickingColour = false
    @State private var pickingEffect = false

    var body: some View {
        HStack(spacing: 2) {
            modeButton(.colour, "Colour")
                .popover(isPresented: $pickingColour) {
                    BacklightPalette(controller: controller)
                }
            modeButton(.screen, screenTitle)
            if ambient.canRunEffects {
                modeButton(.effect, "Effect")
                    .popover(isPresented: $pickingEffect) {
                        QuickEffects(ambient: ambient)
                    }
            }
        }
        .padding(3)
        .background(.quaternary, in: Capsule())
    }

    private func modeButton(_ mode: AmbilightMode, _ title: LocalizedStringKey) -> some View {
        let selected = AmbilightMode(ambient) == mode
        return Button {
            // Browsing patterns should never start the last-used effect.
            if mode != .effect && !selected { mode.apply(to: ambient) }
            pickingColour = mode == .colour && controller.hasBackgroundLight
            pickingEffect = mode == .effect
        } label: {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 25)
                .background(selected ? Theme.amber.opacity(0.24) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}

private struct QuickEffects: View {
    @ObservedObject var ambient: AmbientSync
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 7), count: 2)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Effects").font(.headline)
                Spacer()
                if ambient.isPlayingEffect {
                    Button("Stop", systemImage: "stop.fill") { ambient.stop() }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.medium))
                }
            }
            .frame(height: 20)
            LazyVGrid(columns: columns, spacing: 7) {
                ForEach(SegmentEffect.Pattern.allCases, id: \.self) { pattern in
                    tile(pattern)
                }
            }
        }
        .padding(14)
        .frame(width: 280)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ pattern: SegmentEffect.Pattern) -> some View {
        let active = LightActions.isPlaying(pattern, on: ambient)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button {
            LightActions.toggle(pattern, on: ambient)
        } label: {
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: active ? "stop.fill" : pattern.icon)
                        .foregroundStyle(active ? Theme.amber : .secondary)
                    Text(pattern.displayName)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12, weight: .medium))
                EffectPreview(effect: active ? ambient.effect : EffectSettingsStore.settings(for: pattern),
                              zones: ProductFacts.segmentCount(of: ambient.device) ?? 3,
                              height: 6)
            }
            .padding(10)
            .background(active ? Theme.amber.opacity(0.15) : Theme.Fill.plain, in: shape)
            .overlay(shape.strokeBorder(active ? Theme.amber : Theme.Stroke.hairline, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct BacklightPalette: View {
    let controller: LightController
    @State private var hue = 0.0
    @State private var saturation = 0.0

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Ambilight").font(.headline)
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(Color(packedRGB: rgbValue))
                        .frame(width: 11, height: 11)
                    Text(verbatim: rgbValue.hexColour)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.Fill.plain, in: Capsule())
            }
            HueSaturationPad(hue: $hue, saturation: $saturation) {
                apply(ColorConversion.rgb(hue: hue, saturation: saturation))
            }
            .frame(height: 128)
            HStack(spacing: 0) {
                ForEach(AmbilightPage.quickColours, id: \.self) { rgb in
                    Button { seed(rgb); apply(rgb) } label: {
                        Circle().fill(Color(packedRGB: rgb))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().strokeBorder(.white.opacity(0.28), lineWidth: 1))
                            .overlay {
                                if rgbValue == rgb {
                                    Circle().stroke(.primary.opacity(0.8), lineWidth: 1.5).padding(-3)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: rgb.hexColour))
                }
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear {
            seed(controller.state.segmentColors.first ?? controller.state.backgroundRGB ?? 0xFFFFFF)
        }
    }

    private var rgbValue: Int {
        // The pad stores hue and saturation only. Preserve each swatch's
        // original brightness in the label and selection ring.
        for rgb in AmbilightPage.quickColours {
            let hs = ColorConversion.hueSaturation(fromRGB: rgb)
            if hs.hue == hue && hs.saturation == saturation { return rgb }
        }
        return ColorConversion.rgb(hue: hue, saturation: saturation)
    }

    private func seed(_ rgb: Int) {
        let hs = ColorConversion.hueSaturation(fromRGB: rgb)
        hue = hs.hue
        saturation = hs.saturation
    }

    private func apply(_ rgb: Int) {
        if let count = controller.segmentCount, controller.device.colorMethod == .backgroundSetRGB {
            controller.setSegmentColors(Array(repeating: rgb, count: count))
        } else {
            if controller.ambient.isRunning { controller.ambient.stop() }
            if !controller.state.backgroundIsOn { controller.setBackgroundPower(true) }
            controller.setBackgroundColor(rgb: rgb)
        }
    }
}

// MARK: - Favourites

/// Up to four one-press chips: scenes and effects starred in the window.
///
/// The one that is on the light right now is amber, and pressing a playing
/// effect stops it — so the row is also the way out of what it started.
private struct FavouritesRow: View {
    @ObservedObject var controller: LightController
    @ObservedObject var ambient: AmbientSync

    @EnvironmentObject private var layout: PanelLayout
    @EnvironmentObject private var presets: PresetStore
    @EnvironmentObject private var ledger: EffectLedger

    var body: some View {
        let favourites = layout.favourites(presets: presets.all,
                                           deviceEffects: controller.supportsColorEffects,
                                           livePatterns: ambient.canRunEffects)
        if !favourites.isEmpty {
            HStack(spacing: 6) {
                ForEach(favourites) { favourite in
                    Button { activate(favourite) } label: {
                        favourite.title
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton(prominent: isActive(favourite))
                    .controlSize(.large)
                    .accessibilityAddTraits(isActive(favourite) ? .isSelected : [])
                }
            }
            .forgetsEndedFlows(of: controller, in: ledger)
        }
    }

    private func isActive(_ favourite: Favourite) -> Bool {
        switch favourite {
        case .preset(let preset):
            LightActions.isShowing(preset, on: controller)
        case .deviceEffect(let effect):
            LightActions.isPlaying(effect, on: controller, ledger: ledger)
        case .livePattern(let pattern):
            LightActions.isPlaying(pattern, on: ambient)
        }
    }

    private func activate(_ favourite: Favourite) {
        switch favourite {
        case .preset(let preset):
            LightActions.apply(preset, on: controller, ledger: ledger)
        case .deviceEffect(let effect):
            LightActions.toggle(effect, on: controller, ledger: ledger)
        case .livePattern(let pattern):
            LightActions.toggle(pattern, on: ambient)
        }
    }
}
