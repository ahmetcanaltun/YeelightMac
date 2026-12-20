//
//  MainWindow.swift
//  YeelightMac
//

import SwiftUI
import Combine
import YeelightKit

/// Where the window is.
///
/// Shared between the window and the popover, so the popover's gear can open
/// the window on Settings and a link like "Add by IP…" on Devices.
@MainActor
final class WindowRouter: ObservableObject {
    /// Remembered across launches: the window comes back on the page it was
    /// left on, which is usually the one that is used.
    @Published var page: WindowPage {
        didSet { UserDefaults.standard.set(page.rawValue, forKey: Self.pageKey) }
    }
    /// Whether the window is on screen, so closing the popover does not stop
    /// an effect the window is still showing.
    @Published var windowIsOpen = false

    private static let pageKey = "window.page"

    init() {
        page = UserDefaults.standard.string(forKey: Self.pageKey)
            .flatMap(WindowPage.init(rawValue:)) ?? .light
    }
}

/// The window's sidebar, top to bottom.
enum WindowPage: String, CaseIterable, Identifiable, Hashable {
    case light, ambilight, effects, scenes, devices, settings, log

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .light: "Light"
        case .ambilight: "Ambilight"
        case .effects: "Effects"
        case .scenes: "Scenes"
        case .devices: "Devices"
        case .settings: "Settings"
        case .log: "Log"
        }
    }

    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .ambilight: "light.panel"
        case .effects: "sparkles"
        case .scenes: "square.grid.2x2"
        case .devices: "lightbulb"
        case .settings: "gearshape"
        case .log: "line.3.horizontal"
        }
    }
}

/// The desktop window: everything, organised.
///
/// The popover is the ten-second surface and only has room for what is done
/// daily; this is where the rest lives, a page per subject rather than one
/// long column, so nothing here is more than one click from the sidebar.
struct MainWindowView: View {
    @EnvironmentObject private var vm: AppViewModel
    @EnvironmentObject private var router: WindowRouter
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        NavigationSplitView {
            List(WindowPage.allCases, selection: Binding<WindowPage?>(
                get: { router.page },
                set: { if let page = $0 { router.page = page } })) { page in
                    Label(page.title, systemImage: page.symbol).tag(page)
                }
                .navigationSplitViewColumnWidth(min: 170, ideal: 184, max: 240)
                .safeAreaInset(edge: .bottom) { sidebarFooter }
        } detail: {
            detail
                .navigationTitle(router.page.title)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        if let controller = vm.controller {
                            WindowToolbarControls(controller: controller,
                                                  devices: vm.devices,
                                                  onSelect: vm.select)
                        }
                    }
                }
        }
        .frame(minWidth: 760, minHeight: 520)
        .onAppear { router.windowIsOpen = true }
        .onDisappear(perform: windowClosed)
    }

    private var sidebarFooter: some View {
        HStack(spacing: 6) {
            // Saved, not "on the LAN": the list keeps every light ever found,
            // and one switched off at the wall is still in it. Discovery does
            // not keep a per-sweep tally the window could honestly count.
            if let controller = vm.controller {
                SidebarConnection(controller: controller)
            } else {
                Text("\(vm.devices.count) saved lights")
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, Theme.Space.medium)
    }

    @ViewBuilder
    private var detail: some View {
        switch router.page {
        case .devices: DevicesPage()
        case .settings: SettingsPage()
        case .log: LogPage()
        case .light, .ambilight, .effects, .scenes:
            if let controller = vm.controller {
                // Rebuild cleanly on device switch rather than animating one
                // light's state into another's.
                LightPageHost(controller: controller, page: router.page)
                    .id(controller.device.id)
            } else {
                NoLightView()
            }
        }
    }

    /// Only ours are stopped; see ``PopoverView``. The popover is closed by
    /// the time anyone closes this, so there is nothing else showing it.
    private func windowClosed() {
        router.windowIsOpen = false
        guard !settings.keepEffectsWhenPanelCloses,
              let ambient = vm.controller?.ambient,
              ambient.isPlayingEffect else { return }
        ambient.stop()
    }
}

private struct SidebarConnection: View {
    let controller: LightController
    @State private var status: ConnectionStatus = .disconnected

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(status: status)
            Text(verbatim: status.localizedDescription)
        }
        .onReceive(controller.$status.removeDuplicates()) { status = $0 }
    }
}

/// A light page, or why there is none yet.
///
/// Holds only what it decides on — the connection status, whether state has
/// arrived, the last error — as deduplicated copies rather than observing the
/// whole controller, so a brightness change does not rebuild the host as well
/// as the page that shows it.
private struct LightPageHost: View {
    let controller: LightController
    let page: WindowPage

    @State private var status: ConnectionStatus = .disconnected
    @State private var stateLoaded = false
    @State private var lastError: String?

    var body: some View {
        VStack(spacing: 0) {
            if status == .connected && stateLoaded {
                // Every page's errors land here, above whichever page it is —
                // a failed effect on Effects is as worth saying as a failed
                // brightness on Light.
                if let lastError {
                    ErrorBanner(message: lastError)
                        .padding([.horizontal, .top], Theme.Space.large)
                        .transition(.opacity)
                }
                switch page {
                case .ambilight: AmbilightPage(controller: controller, ambient: controller.ambient)
                case .effects: EffectsPage(controller: controller, ambient: controller.ambient)
                case .scenes: ScenesPage(controller: controller)
                default: LightPage(controller: controller)
                }
            } else {
                ContentUnavailableView {
                    Label(title, systemImage: symbol)
                } description: {
                    Text(verbatim: lastError ?? status.localizedDescription)
                } actions: {
                    switch status {
                    case .error, .disconnected:
                        Button("Retry") { controller.connect() }.buttonStyle(.glass)
                    case .connected:
                        Button("Refresh") { controller.refreshState() }.buttonStyle(.glass)
                    default:
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: lastError)
        .onReceive(controller.$status.removeDuplicates()) { status = $0 }
        .onReceive(controller.$stateLoaded.removeDuplicates()) { stateLoaded = $0 }
        .onReceive(controller.$lastError.removeDuplicates()) { lastError = $0 }
    }

    private var title: LocalizedStringKey {
        switch status {
        case .error, .disconnected: "Not connected"
        case .connected: "Loading state…"
        case .connecting: "Connecting…"
        case .reconnecting: "Connection dropped. Reconnecting…"
        }
    }

    private var symbol: String {
        switch status {
        case .error, .disconnected: "exclamationmark.triangle"
        default: "antenna.radiowaves.left.and.right"
        }
    }
}

/// Before any light is connected: either none has answered yet, or some are
/// known and none is chosen — two different situations with different ways
/// out, which the old single "no lights found" screen confused.
private struct NoLightView: View {
    @EnvironmentObject private var vm: AppViewModel
    @EnvironmentObject private var router: WindowRouter

    var body: some View {
        if !vm.devices.isEmpty {
            ContentUnavailableView {
                Label("No light selected", systemImage: "lightbulb")
            } description: {
                Text("Choose a light to control.")
            } actions: {
                VStack(spacing: Theme.Space.small) {
                    ForEach(vm.devices) { device in
                        Button { vm.select(device) } label: {
                            Label {
                                Text(verbatim: device.title)
                            } icon: {
                                device.deviceIcon
                            }
                            .frame(minWidth: 220, alignment: .leading)
                        }
                    }
                }
                .buttonStyle(.glass)
            }
        } else if vm.mayBeBlockedFromLocalNetwork {
            ScrollView {
                VStack(spacing: Theme.Space.medium) {
                    PermissionCard(
                        title: "Nothing has answered",
                        message: "Yeelight lights are found by a message sent to the whole network, which macOS blocks unless the app is allowed to use the local network. If your lights are on and nothing appears, that permission is the usual reason.",
                        settings: PermissionCard.Pane.localNetwork,
                        alternative: "A light can also be added by its IP address, which needs no permission.")
                    actions
                }
                .padding(Theme.Space.large)
                .frame(maxWidth: 480)
            }
        } else {
            ContentUnavailableView {
                Label(vm.isSearching ? "Searching…" : "No lights found",
                      systemImage: "lightbulb.slash")
            } description: {
                Text("Lights appear here as they answer discovery. One that discovery cannot reach can be added by IP.")
            } actions: {
                actions
            }
        }
    }

    private var actions: some View {
        HStack(spacing: Theme.Space.small) {
            Button("Search again") { vm.rescan() }
            Button("Add by IP…") { router.page = .devices }
        }
        .buttonStyle(.glass)
    }
}

/// The device picker and the power button, as glass toolbar items.
///
/// Watches only the four things it draws — the name, the glyph, whether the
/// light is on, whether it can be switched — through deduplicated copies, so
/// the toolbar is not re-laid-out by every slider tick and streamed frame.
private struct WindowToolbarControls: View {
    let controller: LightController
    let devices: [YeelightDevice]
    let onSelect: (YeelightDevice) -> Void

    @State private var device: YeelightDevice?
    @State private var isOn = false
    @State private var isReady = false

    var body: some View {
        Menu {
            ForEach(devices) { candidate in
                Button { onSelect(candidate) } label: {
                    if candidate.id == controller.device.id {
                        Label(candidate.title, systemImage: "checkmark")
                    } else {
                        Label { Text(verbatim: candidate.title) } icon: { candidate.deviceIcon }
                    }
                }
            }
            Divider()
            Button("Refresh") { controller.refreshState() }
        } label: {
            Label {
                Text(verbatim: (device ?? controller.device).title)
            } icon: {
                (device ?? controller.device).deviceIcon
                    .foregroundStyle(Theme.amber)
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel("Select device")
        .onReceive(controller.$device.removeDuplicates { !$0.differsInPresentation(from: $1) }) {
            device = $0
        }

        Button { controller.setPower(!isOn) } label: {
            Image(systemName: "power")
        }
        .glassButton(prominent: isOn)
        .disabled(!isReady)
        .accessibilityLabel(isOn ? "Turn off" : "Turn on")
        .help(isOn ? "Turn off" : "Turn on")
        .onReceive(controller.$state.map(\.isOn).removeDuplicates()) { isOn = $0 }
        .onReceive(controller.$status.combineLatest(controller.$stateLoaded)
            .map { $0 == .connected && $1 }
            .removeDuplicates()) { isReady = $0 }
    }
}

// MARK: - Devices

/// The device list.
struct DevicesPage: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var manualIP = ""

    private func addDevice() {
        let address = manualIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        vm.connectManually(to: address)
        manualIP = ""
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(vm.devices) { device in
                        DeviceRow(device: device, isSelected: vm.selectedDevice?.id == device.id) {
                            vm.select(device)
                        }
                            .contextMenu {
                                Button(role: .destructive) { vm.remove(device) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        Divider()
                    }
                }
                .padding(.horizontal, Theme.Space.large)
            }

            Divider()

            VStack(spacing: Theme.Space.small) {
                HStack(spacing: Theme.Space.small) {
                    TextField("IP Address", text: $manualIP)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Manual IP address")
                        .onSubmit(addDevice)
                    Button("Add", action: addDevice)
                        .disabled(manualIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                HStack {
                    Text("A light discovery cannot reach can be added by its address.")
                        .role(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Space.small)
                    Button("Rescan") { vm.rescan() }
                        .controlSize(.small)
                }
            }
            .padding(Theme.Space.large)
        }
    }
}

/// One device, with what it actually told us about itself.
///
/// The advertised `support` list decides every capability question in the app,
/// so having it on screen is what makes "does this device support X" answerable
/// without a packet trace.
private struct DeviceRow: View {
    let device: YeelightDevice
    let isSelected: Bool
    let select: () -> Void
    @State private var showsCapabilities = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            HStack(spacing: Theme.Space.small) {
                Button(action: select) {
                    HStack(spacing: Theme.Space.small) {
                        device.deviceIcon
                            .role(.body, tint: .secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.title).role(.body)
                            // The model code stays here: it is the string worth quoting
                            // when something does not work, and a product name is not.
                            Text(subtitle).role(.caption)
                        }
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                                .accessibilityLabel("Selected")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
        .padding(.vertical, Theme.Space.medium)
    }

    private var subtitle: String {
        [device.host, device.model, device.firmwareVersion.map { "fw \($0)" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            summaryRow("Background light", device.hasBackgroundLight)
            summaryRow("Colour", device.colorMethod != nil,
                       detail: device.colorMethod?.rawValue)
            summaryRow("Scenes", device.supports(.setScene))
            summaryRow("Music mode", device.supports(.setMusic))

            if device.support.isEmpty {
                Text("Added by hand, so it advertised nothing. Every method is assumed to work.")
                    .role(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SectionLabel("ADVERTISED METHODS (\(device.support.count))")
                    .padding(.top, Theme.Space.tight)
                Text(device.support.sorted().joined(separator: ", "))
                    .role(.data)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Space.small)
        .background(Theme.Fill.plain)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
    }

    private func summaryRow(_ label: LocalizedStringKey, _ available: Bool,
                            detail: String? = nil) -> some View {
        HStack(spacing: Theme.Space.small) {
            Image(systemName: available ? "checkmark.circle" : "minus.circle")
                .role(.caption, tint: available ? .green : .secondary)
            Text(label).role(.caption, tint: .primary)
            if let detail {
                Text(detail).role(.data)
            }
        }
    }
}

// MARK: - Log

struct LogPage: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        if let controller = vm.controller {
            LogContent(controller: controller).id(controller.device.id)
        } else {
            ContentUnavailableView("No device selected",
                                   systemImage: "line.3.horizontal",
                                   description: Text("Pick a light to see its log."))
        }
    }
}

/// The log, and only the log.
///
/// Subscribe only to the log so streaming colours do not refresh the list.
private struct LogContent: View {
    let controller: LightController
    @State private var entries: [String] = []
    @State private var query = ""

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = term.isEmpty ? entries : entries.filter { $0.localizedCaseInsensitiveContains(term) }
        let text = lines.joined(separator: "\n")
        VStack(spacing: Theme.Space.medium) {
            HStack {
                TextField("Search log", text: $query)
                    .textFieldStyle(.roundedBorder)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Label("Copy visible entries", systemImage: "doc.on.doc")
                }
                .buttonStyle(.glass)
                .disabled(lines.isEmpty)
            }
            if lines.isEmpty {
                ContentUnavailableView {
                    Label(entries.isEmpty ? "No log entries yet." : "No matching entries",
                          systemImage: entries.isEmpty ? "list.bullet" : "magnifyingglass")
                }
            } else {
                ScrollView {
                    Text(verbatim: text)
                        .role(.data)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
            }
        }
        .padding(Theme.Space.large)
        .onReceive(controller.$logs.removeDuplicates()) { entries = $0 }
    }
}
