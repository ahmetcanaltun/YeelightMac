//
//  MainWindow.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The desktop window: everything the app can do, with room to show it.
///
/// The popover stays a quick panel and is filtered by ``PopoverSettings``; this
/// window is deliberately not configurable, because the reason it exists is that
/// there is space for the whole surface at once.
struct MainWindowView: View {
    @EnvironmentObject var vm: AppViewModel
    @EnvironmentObject var router: WindowRouter

    var body: some View {
        TabView(selection: $router.tab) {
            ControlTab()
                .tabItem { Label("Control", systemImage: "slider.horizontal.3") }
                .tag(WindowRouter.Tab.control)

            ScenesTab()
                .tabItem { Label("Scenes", systemImage: "moon.stars") }
                .tag(WindowRouter.Tab.scenes)

            DevicesTab()
                .tabItem { Label("Devices", systemImage: "list.bullet") }
                .tag(WindowRouter.Tab.devices)

            LogTab()
                .tabItem { Label("Log", systemImage: "terminal") }
                .tag(WindowRouter.Tab.log)

            SettingsTab()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(WindowRouter.Tab.settings)
        }
        .padding()
        .frame(minWidth: 520, idealWidth: 620, minHeight: 460, idealHeight: 640)
    }
}

/// Which tab the main window is showing.
///
/// Shared state rather than `@State` because the popover opens the window
/// *onto a particular tab* — its gear button has to land on Settings, and a
/// selection private to the window could not be told that.
@MainActor
final class WindowRouter: ObservableObject {
    enum Tab: Hashable { case control, scenes, devices, log, settings }

    @Published var tab: Tab = .control
}

// MARK: - Control

private struct ControlTab: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        DeviceScaffold { controller in
            ScrollView {
                LightControls(controller: controller,
                              sections: [.mainLight, .ambilight, .presets, .effects])
                    .padding(4)
            }
        }
    }
}

// MARK: - Scenes

private struct ScenesTab: View {
    var body: some View {
        DeviceScaffold { controller in
            ScrollView {
                LightControls(controller: controller,
                              sections: [.sleepTimer, .screenMatch])
                    .padding(4)
            }
        }
    }
}

// MARK: - Devices

private struct DevicesTab: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var manualIP = ""

    var body: some View {
        VStack(spacing: 12) {
            List {
                ForEach(vm.devices) { device in
                    DeviceRow(device: device, isSelected: vm.selectedDevice?.id == device.id)
                        .contentShape(Rectangle())
                        .onTapGesture { vm.select(device) }
                        .contextMenu {
                            Button(role: .destructive) { vm.remove(device) } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                }
            }

            HStack {
                TextField("IP Address", text: $manualIP)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Manual IP address")
                Button("Connect") {
                    vm.connectManually(to: manualIP)
                    manualIP = ""
                }
                .disabled(manualIP.isEmpty)

                Spacer()

                Button("Rescan") { vm.rescan() }
            }
        }
    }
}

/// One device, with what it actually told us about itself.
///
/// The advertised `support` list decides every capability question in the app,
/// and until now there was nowhere to read it. Having it on screen is what makes
/// "does this device support X" answerable without a packet trace.
private struct DeviceRow: View {
    let device: YeelightDevice
    let isSelected: Bool
    @State private var showsCapabilities = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.displayName).font(.headline)
                    Text(subtitle).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .accessibilityLabel("Selected")
                }
                Button {
                    showsCapabilities.toggle()
                } label: {
                    Image(systemName: showsCapabilities ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show capabilities")
            }

            if showsCapabilities {
                capabilities
            }
        }
        .padding(.vertical, 4)
    }

    private var subtitle: String {
        [device.host, device.model, device.firmwareVersion.map { "fw \($0)" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: 4) {
            summaryRow("Background light", device.hasBackgroundLight)
            summaryRow("Colour", device.colorMethod != nil,
                       detail: device.colorMethod?.rawValue)
            summaryRow("Scenes", device.supports(.setScene))
            summaryRow("Music mode", device.supports(.setMusic))

            if device.support.isEmpty {
                Text("Added by hand, so it advertised nothing. Every method is assumed to work.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("ADVERTISED METHODS (\(device.support.count))")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.top, 4)
                Text(device.support.sorted().joined(separator: ", "))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func summaryRow(_ label: LocalizedStringKey, _ available: Bool,
                            detail: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: available ? "checkmark.circle" : "minus.circle")
                .foregroundColor(available ? .green : .secondary)
                .font(.system(size: 10))
            Text(label).font(.system(size: 11))
            if let detail {
                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Log

private struct LogTab: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        if let controller = vm.controller {
            LogContent(controller: controller)
        } else {
            ContentUnavailableMessage(title: "No device selected",
                                      message: "Pick a device to see its log.")
        }
    }
}

/// Split out so it can hold an `@ObservedObject`: `logs` lives on the controller,
/// and a view observing only `AppViewModel` would never see a line appear.
private struct LogContent: View {
    @ObservedObject var controller: LightController

    var body: some View {
        ScrollView {
            Text(controller.logs.isEmpty
                 ? "No log entries yet."
                 : controller.logs.joined(separator: "\n"))
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(8)
        }
    }
}

// MARK: - Shared scaffolding

/// Device picker, connection state, and whatever the tab wants below it.
///
/// Every device-specific tab needs the same three "there is nothing to show yet"
/// branches, so they live here once.
private struct DeviceScaffold<Content: View>: View {
    @EnvironmentObject var vm: AppViewModel
    @ViewBuilder let content: (LightController) -> Content

    var body: some View {
        VStack(spacing: 12) {
            if let controller = vm.controller {
                DeviceHeader(controller: controller, devices: vm.devices,
                             onSelect: vm.select)
                Divider()
                DeviceBody(controller: controller) { content(controller) }
                    .id(controller.device.id)
            } else {
                ContentUnavailableMessage(
                    title: vm.isSearching ? "Searching for devices" : "No devices found",
                    message: "Devices appear here as they answer discovery, or add one by IP in the Devices tab.")
            }
        }
    }
}

/// Chooses between the loading, error and ready states of one device.
private struct DeviceBody<Content: View>: View {
    @ObservedObject var controller: LightController
    @ViewBuilder let content: () -> Content

    var body: some View {
        switch controller.status {
        case .connected where controller.stateLoaded:
            VStack(spacing: 12) {
                if let error = controller.lastError {
                    ErrorBanner(message: error)
                }
                content()
            }
        case .connected, .connecting, .reconnecting:
            VStack(spacing: 12) {
                ProgressView()
                Text(loadingMessage)
                    .font(.callout)
                    .foregroundColor(.secondary)
                // Reachable now: a refresh that succeeds clears the loading state,
                // so this is a real way out rather than decoration.
                Button("Refresh") { controller.refreshState() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error, .disconnected:
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundColor(.orange)
                Text(controller.lastError ?? "Not connected")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") { controller.connect() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var loadingMessage: LocalizedStringKey {
        switch controller.status {
        case .connecting: "Connecting…"
        case .reconnecting: "Connection dropped. Reconnecting…"
        default: "Loading state…"
        }
    }
}

/// The device picker plus a live status dot.
///
/// Takes an `@ObservedObject` deliberately. `LightController` is nested inside
/// `AppViewModel`, so a header that reached through the view model would show
/// whatever the status was the last time *the view model* changed — which is how
/// the popover ended up displaying "connecting" beside a connected device.
struct DeviceHeader: View {
    @ObservedObject var controller: LightController
    let devices: [YeelightDevice]
    let onSelect: (YeelightDevice) -> Void

    var body: some View {
        HStack {
            Menu {
                ForEach(devices) { device in
                    Button { onSelect(device) } label: {
                        if device.id == controller.device.id {
                            Label(device.displayName, systemImage: "checkmark")
                        } else {
                            Text(device.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb.fill")
                        .font(.system(size: 14))
                        .accessibilityHidden(true)
                    Text(controller.device.displayName)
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

            Spacer()

            Text(controller.status.localizedDescription)
                .font(.caption)
                .foregroundColor(.secondary)
            StatusDot(status: controller.status)
                .accessibilityLabel("Connection status: \(controller.status.localizedDescription)")
        }
    }
}

/// A plain empty state. `ContentUnavailableView` needs macOS 14.4, and the
/// deployment target is 14.0.
struct ContentUnavailableMessage: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
