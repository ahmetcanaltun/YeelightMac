//
//  Views.swift
//  YeelightMac
//

import SwiftUI

struct PopoverView: View {
    @EnvironmentObject var vm: AppViewModel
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
                    Text(vm.selectedDevice?.displayName ?? "No Device")
                        .font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            if let client = vm.client {
                StatusDot(status: client.status)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var connectingView: some View {
        VStack(spacing: 20) {
            if vm.client?.status == .connecting {
                ProgressView().scaleEffect(1.2)
                Text("Connecting to \(vm.selectedDevice?.displayName ?? "device")...")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else if vm.client?.status == .error {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundColor(.orange)
                Text(vm.client?.lastError ?? "Connection failed")
                    .font(.callout)
                    .foregroundColor(.secondary)
            } else {
                ProgressView().scaleEffect(1.2)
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

            Spacer()

            Button(action: { vm.client?.refreshState() }) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.03))
    }

    func openSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}

// MARK: - Connected Content View (Observes Client)

struct ConnectedContentView: View {
    @ObservedObject var client: YeelightClient
    @Binding var brightness: Double
    @Binding var colorTemp: Double
    @Binding var bgBrightness: Double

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

                Divider().opacity(0.3)

                // Background Light
                bgLightSection

                Divider().opacity(0.3)

                // Presets
                presetsSection

                Divider().opacity(0.3)

                // Effects
                effectsSection
            }
            .padding(20)
        }
        .onAppear {
            syncState()
            client.refreshState()
        }
        .onChange(of: client.state.brightness) { val in brightness = Double(val) }
        .onChange(of: client.state.ct) { val in colorTemp = Double(val) }
        .onChange(of: client.state.bgBrightness) { val in bgBrightness = Double(val) }
    }

    private func syncState() {
        brightness = Double(client.state.brightness)
        colorTemp = Double(max(1700, client.state.ct))
        bgBrightness = Double(client.state.bgBrightness)
    }

    private var mainLightSection: some View {
        VStack(spacing: 16) {
            SectionHeader(title: "Display Light", isOn: Binding(
                get: { client.state.power },
                set: { client.setPower($0) }
            ))

            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "sun.min").foregroundColor(.secondary)
                    Slider(value: $brightness, in: 1...100, onEditingChanged: { editing in
                        if !editing { client.setBrightness(Int(brightness)) }
                    })
                    Image(systemName: "sun.max").foregroundColor(.secondary)
                }

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        Text("2700K").font(.caption).foregroundColor(.secondary)
                        Slider(value: $colorTemp, in: 1700...6500, onEditingChanged: { editing in
                            if !editing { client.setCt(Int(colorTemp)) }
                        })
                        Text("6500K").font(.caption).foregroundColor(.secondary)
                    }

                    HStack(spacing: 8) {
                        PillButton(label: "Warm", isSelected: Int(colorTemp) == 2700) {
                            colorTemp = 2700; client.setCt(2700)
                        }
                        PillButton(label: "Neutral", isSelected: Int(colorTemp) == 4000) {
                            colorTemp = 4000; client.setCt(4000)
                        }
                        PillButton(label: "Cool", isSelected: Int(colorTemp) == 6500) {
                            colorTemp = 6500; client.setCt(6500)
                        }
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

            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "sun.min").foregroundColor(.secondary)
                    Slider(value: $bgBrightness, in: 1...100, onEditingChanged: { editing in
                        if !editing { client.setBgBrightness(Int(bgBrightness)) }
                    })
                    Image(systemName: "sun.max").foregroundColor(.secondary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ColorCircle(color: .red) { client.setBgRgb(0xFF0000) }
                        ColorCircle(color: .blue) { client.setBgRgb(0x0000FF) }
                        ColorCircle(color: .green) { client.setBgRgb(0x00FF00) }
                        ColorCircle(color: .purple) { client.setBgRgb(0x800080) }
                        ColorCircle(color: .orange) { client.setBgRgb(0xFFA500) }
                        ColorCircle(color: .cyan) { client.setBgRgb(0x00FFFF) }
                        ColorCircle(color: .white) { client.setBgRgb(0xFFFFFF) }
                    }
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
    let title: String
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

struct PillButton: View {
    let label: String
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
    let name: String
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

struct ColorCircle: View {
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 24, height: 24)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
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
                List(vm.discovery.discoveredDevices) { dev in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(dev.displayName).font(.headline)
                            Text(dev.ip).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        if vm.selectedDevice?.id == dev.id {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { vm.selectDevice(dev) }
                }

                Divider()

                HStack {
                    TextField("IP Address", text: $manualIP)
                        .textFieldStyle(.roundedBorder)
                    Button("Connect") {
                        vm.connectManual(ip: manualIP)
                    }
                    .disabled(manualIP.isEmpty)
                }
                .padding()
            }
            .tabItem { Label("Devices", systemImage: "list.bullet") }

            ScrollView {
                Text(vm.client?.logs.joined(separator: "\n") ?? "No logs")
                    .font(.system(.caption, design: .monospaced))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .tabItem { Label("Console", systemImage: "terminal") }
        }
        .frame(width: 450, height: 350)
        .padding()
    }
}
