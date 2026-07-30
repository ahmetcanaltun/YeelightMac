//
//  Views.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

struct PopoverView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var brightness: Double = 50
    @State private var colorTemp: Double = 4000
    @State private var bgBrightness: Double = 50

    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView

            Divider()

            // Content
            if let controller = vm.controller {
                ConnectedContentView(controller: controller,
                                    brightness: $brightness,
                                    colorTemp: $colorTemp,
                                    bgBrightness: $bgBrightness)
                    .id(controller.device.id) // Force view recreation when device changes
            } else {
                searchingView
            }

            Divider()

            // Footer
            footerView
        }
        .frame(width: 360)
        .background(Material.ultraThin)
    }

    private var headerView: some View {
        HStack {
            Menu {
                ForEach(vm.devices) { dev in
                    Button(action: { vm.select(dev) }) {
                        if vm.selectedDevice?.id == dev.id {
                            Label(dev.displayName, systemImage: "checkmark")
                        } else {
                            Text(dev.displayName)
                        }
                    }
                }
                Divider()
                Button("Settings...") { openSettings() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb.fill")
                        .font(.system(size: 14))
                        .accessibilityHidden(true)
                    Text(vm.selectedDevice?.displayName ?? "No Device")
                        .font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Select device")
            .accessibilityHint("Currently selected: \(vm.selectedDevice?.displayName ?? "None")")

            Spacer()

            if let controller = vm.controller {
                StatusDot(status: controller.status)
                    .accessibilityLabel("Connection status: \(controller.status.localizedDescription)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    /// Shown only while there is no client at all. Connection progress and
    /// errors belong to a live client and are rendered by `ConnectedContentView`.
    private var searchingView: some View {
        VStack(spacing: 20) {
            ProgressView()
                .scaleEffect(1.2)
                .accessibilityLabel("Searching for devices")
            Text("Searching...")
                .font(.callout)
                .foregroundColor(.secondary)

            Button("Retry") {
                vm.rescan()
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Search for devices again")
        }
        .frame(height: 200)
        .frame(maxWidth: .infinity)
    }

    private var footerView: some View {
        HStack {
            Button(action: { openSettings() }) {
                Image(systemName: "gear")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")

            Spacer()

            Button(action: { vm.controller?.refreshState() }) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh")
            .accessibilityHint("Refresh device state")

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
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

    private func openSettings() {
        // The app is an LSUIElement, so it has to be activated explicitly or the
        // settings window opens behind whatever the user is currently looking at.
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: SettingsWindow.id)
    }
}

// MARK: - Connected Content View (Observes Client)

struct ConnectedContentView: View {
    @ObservedObject var controller: LightController
    @Binding var brightness: Double
    @Binding var colorTemp: Double
    @Binding var bgBrightness: Double
    @State private var isUserEditing = false
    @State private var hue: Double = 0.0
    @State private var saturation: Double = 1.0
    @State private var showColorPicker = false

    var body: some View {
        if controller.status == .connected {
            if controller.stateLoaded {
                connectedContent
            } else {
                loadingContent
            }
        } else {
            connectingContent
        }
    }

    private var loadingContent: some View {
        VStack(spacing: 16) {
            ProgressView()
                .scaleEffect(1.2)
                .accessibilityLabel("Loading device state")
            Text("Loading state...")
                .font(.callout)
                .foregroundColor(.secondary)
        }
        .frame(height: 200)
        .frame(maxWidth: .infinity)
    }

    private var connectedContent: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Main Light
                mainLightSection

                // Background Light — only for devices that actually have one.
                // Manually added devices report no capabilities at all, so an
                // empty support list is treated as "unknown" and still shown.
                if controller.hasBackgroundLight {
                    Divider().opacity(0.3)
                    bgLightSection
                }

                Divider().opacity(0.3)

                // Presets
                presetsSection

                if controller.supportsSleepTimer {
                    Divider().opacity(0.3)
                    sleepTimerSection
                }

                // Effects need an RGB-capable endpoint; CT-only devices have none.
                if controller.supportsColorEffects {
                    Divider().opacity(0.3)
                    effectsSection

                    Divider().opacity(0.3)
                    AmbientSection(ambient: controller.ambient)
                }
            }
            .padding(20)
        }
        .onAppear {
            syncState()
        }
        .onChange(of: controller.state.brightness) { _, newValue in
            guard !isUserEditing else { return }
            brightness = Double(newValue)
        }
        .onChange(of: controller.state.colorTemperature) { _, newValue in
            guard !isUserEditing else { return }
            colorTemp = Double(newValue)
        }
        .onChange(of: controller.state.backgroundBrightness) { _, newValue in
            guard !isUserEditing else { return }
            bgBrightness = Double(newValue)
        }
    }

    private func syncState() {
        brightness = Double(controller.state.brightness)
        colorTemp = Double(max(1700, controller.state.colorTemperature))
        bgBrightness = Double(controller.state.backgroundBrightness)
        if let rgb = controller.state.backgroundRGB {
            let hs = ColorConversion.hueSaturation(fromRGB: rgb)
            hue = hs.hue
            saturation = hs.saturation
        }
    }

    private var mainLightSection: some View {
        VStack(spacing: 16) {
            SectionHeader(title: "Display Light", isOn: Binding(
                get: { controller.state.isOn },
                set: { controller.setPower($0) }
            ))

            VStack(spacing: 20) {
                HStack(spacing: 12) {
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

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Text("2700K").font(.caption).foregroundColor(.secondary)
                        Slider(value: $colorTemp, in: 1700...6500, onEditingChanged: { editing in
                            isUserEditing = editing
                            if !editing { controller.setColorTemperature(Int(colorTemp)) }
                        })
                        .accessibilityLabel("Color temperature")
                        .accessibilityValue("\(Int(colorTemp)) Kelvin")
                        Text("6500K").font(.caption).foregroundColor(.secondary)
                    }

                    HStack(spacing: 8) {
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
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var bgLightSection: some View {
        VStack(spacing: 16) {
            SectionHeader(title: "Ambilight", isOn: Binding(
                get: { controller.state.backgroundIsOn },
                set: { controller.setBackgroundPower($0) }
            ))

            HStack(spacing: 12) {
                // Brightness slider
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

                // Color button with popover
                Button(action: { showColorPicker.toggle() }) {
                    Circle()
                        .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.3), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Select color")
                .popover(isPresented: $showColorPicker, arrowEdge: .bottom) {
                    VStack(spacing: 16) {
                        Text("Color")
                            .font(.headline)

                        // Hue slider
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Hue")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            HueSlider(hue: $hue) {
                                let rgb = ColorConversion.rgb(hue: hue, saturation: saturation)
                                controller.setBackgroundColor(rgb: rgb)
                            }
                            .frame(height: 28)
                        }

                        // Saturation slider
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Saturation")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            SaturationSlider(hue: hue, saturation: $saturation) {
                                let rgb = ColorConversion.rgb(hue: hue, saturation: saturation)
                                controller.setBackgroundColor(rgb: rgb)
                            }
                            .frame(height: 28)
                        }

                        // Preview
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(hue: hue, saturation: saturation, brightness: 1))
                            .frame(height: 40)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                    }
                    .padding()
                    .frame(width: 220)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PRESETS")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(Preset.all) { preset in
                    ScenePill(name: preset.name, icon: preset.icon) {
                        // The sliders are driven from the preset's own values so
                        // they do not snap back while the device catches up.
                        brightness = Double(preset.main.brightness)
                        if let kelvin = preset.main.colorTemperature {
                            colorTemp = Double(kelvin)
                        }
                        if case .scene(let scene) = preset.background {
                            bgBrightness = Double(scene.brightness)
                        }
                        controller.apply(preset)
                    }
                }
            }
        }
    }

    /// The device runs the countdown itself, so these survive quitting the app.
    private var sleepTimerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SLEEP TIMER")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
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
        VStack(alignment: .leading, spacing: 12) {
            Text("EFFECTS")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                ScenePill(name: "Police", icon: "light.beacon.max") {
                    controller.setPower(true)
                    controller.startEffect(.police)
                }
                ScenePill(name: "Rainbow", icon: "rainbow") {
                    controller.setPower(true)
                    controller.startEffect(.rainbow)
                }
                ScenePill(name: "Stop", icon: "stop.circle") {
                    controller.stopEffect()
                }
            }
        }
    }

    private var connectingContent: some View {
        VStack(spacing: 20) {
            if controller.status == .connecting {
                ProgressView().scaleEffect(1.2)
                Text("Connecting to \(controller.device.displayName)...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else if controller.status == .error {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundColor(.orange)
                Text(controller.lastError ?? "Connection failed")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                ProgressView().scaleEffect(1.2)
                Text("Searching...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            Button("Retry") {
                controller.connect()
            }
            .buttonStyle(.bordered)
        }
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SCREEN MATCH")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { ambient.isRunning },
                    set: { $0 ? ambient.start() : ambient.stop() }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("Match the light to the screen")
            }

            if let message = statusMessage {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundColor(ambient.lastError == nil ? .secondary : .orange)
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
        case .musicMode: return "Following the screen in real time."
        case .paced: return "This light has no music mode, so colours fade over two seconds."
        case nil: return "Matches the light to the average colour of your screen."
        }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title).font(.headline)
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
            .fill(status == .connected ? Color.green :
                  status == .connecting ? Color.orange :
                  status == .error ? Color.red : Color.gray)
            .frame(width: 8, height: 8)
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
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color.primary.opacity(0.1))
                .foregroundColor(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ScenePill: View {
    let name: LocalizedStringKey
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 12))
                Text(name).font(.system(size: 12))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

struct SettingsView: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var manualIP: String = ""

    var body: some View {
        TabView {
            VStack(spacing: 0) {
                List {
                    ForEach(vm.devices) { dev in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(dev.displayName).font(.headline)
                                Text(dev.host).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if vm.selectedDevice?.id == dev.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                                    .accessibilityLabel("Selected")
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { vm.select(dev) }
                        .accessibilityLabel("\(dev.displayName), \(dev.host)")
                        .accessibilityHint(vm.selectedDevice?.id == dev.id ? "Currently selected" : "Tap to select")
                        .contextMenu {
                            Button(role: .destructive) {
                                vm.remove(dev)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }

                Divider()

                HStack {
                    TextField("IP Address", text: $manualIP)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Manual IP address")
                        .accessibilityHint("Enter device IP address manually")
                    Button("Connect") {
                        vm.connectManually(to: manualIP)
                        manualIP = ""
                    }
                    .disabled(manualIP.isEmpty)
                    .accessibilityHint("Connect to device at entered IP address")
                }
                .padding()
            }
            .tabItem { Label("Devices", systemImage: "list.bullet") }

            ScrollView {
                Text(vm.controller?.logs.joined(separator: "\n") ?? "No logs")
                    .font(.system(.caption, design: .monospaced))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .tabItem { Label("Console", systemImage: "terminal") }
        }
        .frame(width: 450, height: 350)
        .padding()
    }
}
