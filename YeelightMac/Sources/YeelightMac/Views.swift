//
//  Views.swift
//  YeelightMac
//

import SwiftUI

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
            if let client = vm.client {
                ConnectedContentView(client: client,
                                    brightness: $brightness,
                                    colorTemp: $colorTemp,
                                    bgBrightness: $bgBrightness)
                    .id(client.device.id) // Force view recreation when device changes
            } else {
                connectingView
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
                ForEach(vm.discovery.discoveredDevices) { dev in
                    Button(action: { vm.selectDevice(dev) }) {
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

            if let client = vm.client {
                StatusDot(status: client.status)
                    .accessibilityLabel("Connection status: \(client.status.localizedDescription)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var connectingView: some View {
        VStack(spacing: 20) {
            if vm.client?.status == .connecting {
                ProgressView()
                    .scaleEffect(1.2)
                    .accessibilityLabel("Connecting")
                Text("Connecting to \(vm.selectedDevice?.displayName ?? "device")...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else if vm.client?.status == .error {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundColor(.orange)
                    .accessibilityHidden(true)
                Text(vm.client?.lastError ?? "Connection failed")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .accessibilityLabel("Error: \(vm.client?.lastError ?? "Connection failed")")
            } else {
                ProgressView()
                    .scaleEffect(1.2)
                    .accessibilityLabel("Searching for devices")
                Text("Searching...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            Button("Retry") {
                if let device = vm.selectedDevice {
                    vm.selectDevice(device)
                }
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Retry connection to device")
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

            Button(action: { vm.client?.refreshState() }) {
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
        .background(Color.black.opacity(0.03))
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
    @ObservedObject var client: YeelightClient
    @Binding var brightness: Double
    @Binding var colorTemp: Double
    @Binding var bgBrightness: Double
    @State private var isUserEditing = false
    @State private var hue: Double = 0.0
    @State private var saturation: Double = 1.0
    @State private var showColorPicker = false

    var body: some View {
        if client.status == .connected {
            if client.stateLoaded {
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
                if hasBackgroundLight {
                    Divider().opacity(0.3)
                    bgLightSection
                }

                Divider().opacity(0.3)

                // Presets
                presetsSection

                // Effects need an RGB-capable endpoint; CT-only devices have none.
                if client.supportsColorEffects {
                    Divider().opacity(0.3)
                    effectsSection
                }
            }
            .padding(20)
        }
        .onAppear {
            syncState()
        }
        .onChange(of: client.state.brightness) { _, newValue in
            guard !isUserEditing else { return }
            brightness = Double(newValue)
        }
        .onChange(of: client.state.ct) { _, newValue in
            guard !isUserEditing else { return }
            colorTemp = Double(newValue)
        }
        .onChange(of: client.state.bgBrightness) { _, newValue in
            guard !isUserEditing else { return }
            bgBrightness = Double(newValue)
        }
    }

    private var hasBackgroundLight: Bool {
        client.device.support.isEmpty || client.device.supports("bg_set_power")
    }

    private func syncState() {
        brightness = Double(client.state.brightness)
        colorTemp = Double(max(1700, client.state.ct))
        bgBrightness = Double(client.state.bgBrightness)
        if let rgb = client.state.bgRgb {
            let (h, s) = rgbToHueSaturation(rgb)
            hue = h
            saturation = s
        }
    }

    private func rgbToHueSaturation(_ rgb: Int) -> (Double, Double) {
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0

        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        var h: Double = 0
        let s: Double = maxC == 0 ? 0 : delta / maxC

        if delta > 0 {
            if maxC == r {
                h = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                h = (b - r) / delta + 2
            } else {
                h = (r - g) / delta + 4
            }
            h = h / 6
            if h < 0 { h += 1 }
        }

        return (h, s)
    }

    private var mainLightSection: some View {
        VStack(spacing: 16) {
            SectionHeader(title: "Display Light", isOn: Binding(
                get: { client.state.power },
                set: { client.setPower($0) }
            ))

            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "sun.min")
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                    Slider(value: $brightness, in: 1...100, onEditingChanged: { editing in
                        isUserEditing = editing
                        if !editing { client.setBrightness(Int(brightness)) }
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
                            if !editing { client.setCt(Int(colorTemp)) }
                        })
                        .accessibilityLabel("Color temperature")
                        .accessibilityValue("\(Int(colorTemp)) Kelvin")
                        Text("6500K").font(.caption).foregroundColor(.secondary)
                    }

                    HStack(spacing: 8) {
                        PillButton(label: "Warm", isSelected: Int(colorTemp) == 2700) {
                            colorTemp = 2700; client.setCt(2700)
                        }
                        .accessibilityHint("Set color temperature to 2700K")
                        PillButton(label: "Neutral", isSelected: Int(colorTemp) == 4000) {
                            colorTemp = 4000; client.setCt(4000)
                        }
                        .accessibilityHint("Set color temperature to 4000K")
                        PillButton(label: "Cool", isSelected: Int(colorTemp) == 6500) {
                            colorTemp = 6500; client.setCt(6500)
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
                get: { client.state.bgPower },
                set: { client.setBgPower($0) }
            ))

            HStack(spacing: 12) {
                // Brightness slider
                Image(systemName: "sun.min")
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
                Slider(value: $bgBrightness, in: 1...100, onEditingChanged: { editing in
                    isUserEditing = editing
                    if !editing { client.setBgBrightness(Int(bgBrightness)) }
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
                                let rgb = hueToRgb(hue, saturation: saturation)
                                client.setBgRgb(rgb)
                            }
                            .frame(height: 28)
                        }

                        // Saturation slider
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Saturation")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            SaturationSlider(hue: hue, saturation: $saturation) {
                                let rgb = hueToRgb(hue, saturation: saturation)
                                client.setBgRgb(rgb)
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

    private func hueToRgb(_ h: Double, saturation s: Double) -> Int {
        let v: Double = 1.0 // Full brightness
        let c = v * s
        let x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c

        var r: Double = 0, g: Double = 0, b: Double = 0
        let hue6 = h * 6

        if hue6 < 1 {
            r = c; g = x; b = 0
        } else if hue6 < 2 {
            r = x; g = c; b = 0
        } else if hue6 < 3 {
            r = 0; g = c; b = x
        } else if hue6 < 4 {
            r = 0; g = x; b = c
        } else if hue6 < 5 {
            r = x; g = 0; b = c
        } else {
            r = c; g = 0; b = x
        }

        let red = Int((r + m) * 255)
        let green = Int((g + m) * 255)
        let blue = Int((b + m) * 255)
        return (red << 16) | (green << 8) | blue
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PRESETS")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ScenePill(name: "Work", icon: "briefcase") {
                    client.stopAnimation()
                    brightness = 100; colorTemp = 5000
                    client.setPower(true); client.setBrightness(100); client.setCt(5000)
                    client.setBgPower(false)
                }
                ScenePill(name: "Reading", icon: "book") {
                    client.stopAnimation()
                    brightness = 60; colorTemp = 4000
                    client.setPower(true); client.setBrightness(60); client.setCt(4000)
                    client.setBgPower(false)
                }
                ScenePill(name: "Gaming", icon: "gamecontroller") {
                    client.stopAnimation()
                    brightness = 80; colorTemp = 6500; bgBrightness = 100
                    client.setPower(true); client.setBrightness(80); client.setCt(6500)
                    client.setBgPower(true); client.setBgBrightness(100); client.setBgRgb(0x800080)
                }
                ScenePill(name: "Cozy", icon: "cup.and.saucer") {
                    client.stopAnimation()
                    brightness = 30; colorTemp = 2700; bgBrightness = 30
                    client.setPower(true); client.setBrightness(30); client.setCt(2700)
                    client.setBgPower(true); client.setBgBrightness(30); client.setBgRgb(0xFF4500)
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
                    client.setPower(true)
                    client.startPoliceMode()
                }
                ScenePill(name: "Rainbow", icon: "rainbow") {
                    client.setPower(true)
                    client.startRainbowMode()
                }
                ScenePill(name: "Stop", icon: "stop.circle") {
                    client.stopAnimation()
                }
            }
        }
    }

    private var connectingContent: some View {
        VStack(spacing: 20) {
            if client.status == .connecting {
                ProgressView().scaleEffect(1.2)
                Text("Connecting to \(client.device.displayName)...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else if client.status == .error {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundColor(.orange)
                Text(client.lastError ?? "Connection failed")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                ProgressView().scaleEffect(1.2)
                Text("Searching...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            }

            Button("Retry") {
                client.connect()
            }
            .buttonStyle(.bordered)
        }
        .frame(height: 200)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Components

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
                    ForEach(vm.discovery.discoveredDevices) { dev in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(dev.displayName).font(.headline)
                                Text(dev.ip).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if vm.selectedDevice?.id == dev.id {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                                    .accessibilityLabel("Selected")
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { vm.selectDevice(dev) }
                        .accessibilityLabel("\(dev.displayName), \(dev.ip)")
                        .accessibilityHint(vm.selectedDevice?.id == dev.id ? "Currently selected" : "Tap to select")
                        .contextMenu {
                            Button(role: .destructive) {
                                vm.removeDevice(dev)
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
                        vm.connectManual(ip: manualIP)
                        manualIP = ""
                    }
                    .disabled(manualIP.isEmpty)
                    .accessibilityHint("Connect to device at entered IP address")
                }
                .padding()
            }
            .tabItem { Label("Devices", systemImage: "list.bullet") }

            ScrollView {
                Text(vm.client?.logs.joined(separator: "\n") ?? "No logs")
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
