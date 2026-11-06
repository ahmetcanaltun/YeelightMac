//
//  Panel.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The panel's fixed metrics.
///
/// One width for both places it appears. The window used to be 880 points wide
/// with a sidebar, which is a document application's shape — this controls two
/// lamps, and at that size it read as an empty room with a slider in it.
enum Panel {
    static let width: CGFloat = 380
    /// The controls scroll between these. The floor stops a popover with one
    /// short section from collapsing to nothing; the ceiling stops a long device
    /// from producing a panel taller than the screen it hangs from.
    static let minBodyHeight: CGFloat = 240
    static let maxBodyHeight: CGFloat = 460
}

/// Where the panel currently is.
///
/// Shared rather than private to each copy, so the menu bar panel and the window
/// are the same panel in the sense that matters: opening Devices in one is not
/// undone by the other still sitting on Light.
@MainActor
final class PanelRouter: ObservableObject {

    /// The places you go and come back from. `nil` is the light itself, which is
    /// where the app lives.
    enum Page: Hashable { case devices, log, settings }

    @Published var tab: PanelTab = .light
    @Published var page: Page?

    var title: LocalizedStringKey {
        switch page {
        case .devices: "Devices"
        case .log: "Log"
        case .settings: "Settings"
        case nil: ""
        }
    }
}

/// The whole interface: header, the light, two tabs, footer.
///
/// The same view is the menu bar popover and the window. `isPopover` only
/// changes what the gear offers, because "open the window" is not an action the
/// window has.
struct PanelView: View {
    @EnvironmentObject var vm: AppViewModel
    @EnvironmentObject var router: PanelRouter
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var layout: PanelLayout
    @Environment(\.openWindow) private var openWindow

    var isPopover = false

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(controller: vm.controller,
                        devices: vm.devices,
                        onSelect: vm.select,
                        isPopover: isPopover,
                        onOpenWindow: openMainWindow)
            Divider()
            page
                // A sub-page is somewhere you went, so it arrives from the side
                // the back button points at and leaves the same way. Bounce is
                // zero deliberately: overshoot belongs to motion a gesture threw,
                // and this is a menu item being clicked.
                .animation(.spring(duration: 0.3, bounce: 0), value: router.page)
            Divider()
            PanelFooter(controller: vm.controller)
        }
        .frame(width: Panel.width)
        .background(.ultraThinMaterial)
        // The one thing the two copies are allowed to disagree about. Set here
        // rather than passed down, because the things that care about it are
        // several layers in and none of the layers between have an opinion.
        .environment(\.panelSurface, isPopover ? .popover : .window)
        .onDisappear(perform: panelClosed)
    }

    @ViewBuilder
    private var page: some View {
        switch router.page {
        case .devices:
            SubPage(title: router.title) { DevicesPage() }.transition(subPage)
        case .log:
            SubPage(title: router.title) { LogPage() }.transition(subPage)
        case .settings:
            SubPage(title: router.title) { SettingsPage() }.transition(subPage)
        case nil:
            if let controller = vm.controller {
                // Rebuild cleanly on device switch rather than animating one
                // light's state into another's.
                ControlsPage(controller: controller, tab: $router.tab)
                    .id(controller.device.id)
                    .transition(.opacity)
            } else {
                SearchingPage().transition(.opacity)
            }
        }
    }

    /// In from the right and back out to the right. The light itself stays put
    /// underneath and only fades — it is the place you are, not a place you
    /// slid away from.
    private var subPage: AnyTransition {
        .move(edge: .trailing).combined(with: .opacity)
    }

    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: MainWindow.id)
    }

    /// Only ours are stopped. A colour flow was handed to the device and is no
    /// longer the app's to end — it survives quitting, which is the reason it
    /// was handed over.
    private func panelClosed() {
        // Arranging is a mode, and a mode you left the panel in is one you have
        // forgotten about by the time you open it again.
        layout.isEditing = false

        guard !settings.keepEffectsWhenPanelCloses,
              let ambient = vm.controller?.ambient,
              ambient.isPlayingEffect else { return }
        ambient.stop()
    }
}

// MARK: - Header

private struct PanelHeader: View {
    let controller: LightController?
    let devices: [YeelightDevice]
    let onSelect: (YeelightDevice) -> Void
    let isPopover: Bool
    let onOpenWindow: () -> Void

    @EnvironmentObject var vm: AppViewModel
    @EnvironmentObject var router: PanelRouter
    @EnvironmentObject var layout: PanelLayout

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            if let controller {
                DeviceMenu(controller: controller, devices: devices, onSelect: onSelect)
            } else {
                Text("No light").role(.body)
            }

            Spacer(minLength: 0)

            // Something driving the light from the app has to be visible from
            // anywhere in the panel, or the only way to find out is to notice
            // the light changing and wonder why.
            DaylightIndicator(tracker: vm.daylight)

            if let controller {
                StatusDot(status: controller.status)
                    .accessibilityLabel("Connection status: \(controller.status.localizedDescription)")
            }

            gear
        }
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, Theme.Space.medium)
    }

    /// Everything that is not about the light in front of you.
    private var gear: some View {
        Menu {
            Button("Devices…") { router.page = .devices }
            Button("Log…") { router.page = .log }
            Button("Settings…") { router.page = .settings }
            Divider()
            // Only from the popover, and only from the light itself. The window
            // shows everything by design, so there is nothing to arrange there —
            // and nothing to arrange on a sub-page either, where starting the
            // mode would drop the user somewhere they did not ask to be.
            if isPopover {
                Button("Arrange Panel…") {
                    router.page = nil
                    layout.isEditing = true
                }
            }
            Button("Refresh") { vm.controller?.refreshState() }
            if isPopover {
                Button("Open Window") { onOpenWindow() }
            }
            Divider()
            Button("Quit") { NSApplication.shared.terminate(nil) }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
    }
}

/// A sun in the header while the day is driving the light — and only then.
///
/// It used to stay on in a hollow, grey form while the tracker was waiting or
/// had stood down, which reads as "still on" at eleven points: the first thing
/// reported about it was a symbol that would not go away after taking the
/// colour over by hand. So it is now binary and means one thing: the day is
/// setting this light right now. Why it is *not*, which is a longer answer,
/// belongs to the Daylight section where there is room for a sentence.
private struct DaylightIndicator: View {
    @ObservedObject var tracker: DaylightTracker

    var body: some View {
        if tracker.activity == .tracking {
            Image(systemName: "sun.horizon.fill")
                .role(.caption, tint: .accentColor)
                .accessibilityLabel("Following the time of day")
        }
    }
}

/// The device picker.
///
/// Takes an `@ObservedObject` deliberately. `LightController` is nested inside
/// `AppViewModel`, so a header that reached through the view model would show
/// whatever was true the last time *the view model* changed — which is how the
/// panel once ended up displaying "connecting" beside a connected device.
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
                        Label(device.title, systemImage: device.symbolName)
                    }
                }
            }
        } label: {
            HStack(spacing: Theme.Space.tight) {
                Image(systemName: controller.device.symbolName).accessibilityHidden(true)
                Text(controller.device.title)
                Image(systemName: "chevron.down")
                    .role(.caption)
                    .accessibilityHidden(true)
            }
            .role(.body)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Select device")
    }
}

// MARK: - Footer

private struct PanelFooter: View {
    let controller: LightController?

    var body: some View {
        HStack {
            if let controller {
                FooterLine(controller: controller)
            } else {
                Text("Nothing connected").role(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, Theme.Space.small)
        .background(Theme.Fill.plain)
    }
}

private struct FooterLine: View {
    @ObservedObject var controller: LightController

    var body: some View {
        // A `String`, so it is *not* run through localization: it is assembled
        // from a device name, an already-localized status, and numbers.
        Text(line)
            .role(.caption)
            // The line carries a percentage and a Kelvin value that change as
            // the sliders move. Proportional digits are different widths, so
            // 9 -> 10 -> 100 reflows the whole footer under the pointer.
            .monospacedDigit()
            .accessibilityElement()
            .accessibilityLabel(line)
    }

    private var line: String {
        var parts = [controller.device.title, controller.status.localizedDescription]
        if controller.stateLoaded {
            if controller.state.isOn {
                parts.append("\(controller.state.brightness)%")
                parts.append("\(controller.state.colorTemperature) K")
            } else {
                parts.append(String(localized: "Off"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - The light

/// The controls, under a drawing of the light they are driving.
private struct ControlsPage: View {
    @ObservedObject var controller: LightController
    @Binding var tab: PanelTab

    @EnvironmentObject private var layout: PanelLayout
    @Environment(\.panelSurface) private var surface

    var body: some View {
        VStack(spacing: 0) {
            // Both copies share one `PanelLayout`, so the window has to check
            // the surface as well — otherwise arranging the popover puts an
            // editing bar on a window nobody asked to edit.
            if surface == .popover && layout.isEditing {
                PanelEditingBar()
                Divider()
            }

            if isReady {
                LightLine(controller: controller, frame: controller.ambient.frame)
                    .padding(.horizontal, Theme.Space.large)
                    .padding(.top, Theme.Space.medium)

                Picker("", selection: $tab) {
                    ForEach(PanelTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, Theme.Space.large)
                .padding(.vertical, Theme.Space.medium)
            }

            content
        }
    }

    private var isReady: Bool {
        controller.status == .connected && controller.stateLoaded
    }

    @ViewBuilder
    private var content: some View {
        switch controller.status {
        case .connected where controller.stateLoaded:
            ScrollView {
                VStack(spacing: Theme.Space.large) {
                    if let error = controller.lastError {
                        ErrorBanner(message: error)
                            // It used to appear between one frame and the next
                            // and shove the controls down under the pointer,
                            // often while a slider was being let go of. Softer
                            // going than coming, and from the edge it belongs to.
                            .transition(.asymmetric(
                                insertion: .move(edge: .top).combined(with: .opacity),
                                removal: .opacity))
                    }
                    LightControls(controller: controller, sections: tab.sections)
                }
                .animation(.easeOut(duration: 0.2), value: controller.lastError)
                .padding(.horizontal, Theme.Space.large)
                .padding(.bottom, Theme.Space.large)
            }
            // A `ScrollView` is flexible vertically and the popover sizes itself
            // to its content, so without a bound of its own it resolves to zero
            // height and the panel comes up empty.
            .frame(minHeight: Panel.minBodyHeight, maxHeight: Panel.maxBodyHeight)

        case .connected, .connecting, .reconnecting:
            PanelMessage {
                ProgressView()
                Text(loadingMessage).role(.body)
                Button("Refresh") { controller.refreshState() }
                    .buttonStyle(.bordered)
            }

        case .error, .disconnected:
            PanelMessage {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundColor(.orange)
                Text(controller.lastError ?? String(localized: "Not connected"))
                    .role(.body)
                    .multilineTextAlignment(.center)
                Button("Retry") { controller.connect() }
                    .buttonStyle(.bordered)
            }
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

/// The light, drawn from whatever is actually driving it.
///
/// Order matters: the sections are the truth about what the light looks like
/// right now, and the device's own reported colour is a second-hand description
/// of a bar that may currently be three different colours.
private struct LightLine: View {
    @ObservedObject var controller: LightController
    /// The frames of a running effect or screen match, which reach here
    /// without going through `controller.state`.
    @ObservedObject var frame: PreviewFrame

    var body: some View {
        LightPreview(colors: colors, brightness: brightness)
            // The light fades between colours — the protocol's own smooth
            // effect — while this drawing of it used to cut. A spring rather
            // than a fixed curve so a colour changed mid-fade carries on from
            // where the line actually is instead of jumping to catch up.
            //
            // Not while an effect or screen matching is streaming, though: those
            // publish a frame every 200 ms, so a 0.4 s spring restarted every
            // 200 ms never settles, and an unsettled animation redraws the line
            // and its blur — and lays out the whole panel — at the display's
            // full refresh rate. Measured at 45-50% CPU for as long as an
            // effect ran with the panel open.
            .animation(controller.ambient.isRunning ? nil : .spring(duration: 0.4, bounce: 0),
                       value: sections)
            .animation(.spring(duration: 0.4, bounce: 0), value: brightness)
            .animation(.spring(duration: 0.4, bounce: 0), value: controller.state.colorTemperature)
    }

    /// What the sections show: the live frame while something streams, the
    /// recorded state otherwise.
    private var sections: [Int] {
        controller.ambient.isRunning && !frame.colors.isEmpty
            ? frame.colors
            : controller.state.segmentColors
    }

    private var colors: [Color] {
        if !sections.isEmpty {
            return sections.map(Color.init(packedRGB:))
        }
        if controller.state.backgroundIsOn, let rgb = controller.state.backgroundRGB {
            return [Color(packedRGB: rgb)]
        }
        // The main light's own colour: a bulb's RGB where it has one, and
        // otherwise its colour temperature drawn as the colour it is — the
        // same conversion the Daylight section uses, so 2700 K reads as warm
        // here too instead of as a white line.
        if controller.mainSupportsColor, let rgb = controller.state.rgb {
            return [Color(packedRGB: rgb)]
        }
        return [Color(packedRGB: ColorConversion.rgb(kelvin: controller.state.colorTemperature))]
    }

    private var brightness: Double {
        if controller.state.isOn { return Double(controller.state.brightness) / 100 }
        if controller.state.backgroundIsOn {
            return Double(controller.state.backgroundBrightness) / 100
        }
        return 0
    }
}

// MARK: - Sub-pages

/// A page you came from somewhere, with the way back.
private struct SubPage<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    @EnvironmentObject var router: PanelRouter

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.Space.small) {
                Button { router.page = nil } label: {
                    // `.headline` to match the title beside it: an SF Symbol
                    // takes its weight from the font, so a chevron left at the
                    // default body weight reads as a hairline next to semibold.
                    // The frame is hit area only — the glyph is a third of it,
                    // and this is the panel's most used control.
                    Image(systemName: "chevron.left")
                        .font(.headline)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Back")

                Text(title).role(.title)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Space.large)
            .padding(.vertical, Theme.Space.small)

            Divider()

            content()
                .frame(minHeight: Panel.minBodyHeight, maxHeight: Panel.maxBodyHeight)
        }
    }
}

/// Before any device has answered.
private struct SearchingPage: View {
    @EnvironmentObject var vm: AppViewModel
    @EnvironmentObject var router: PanelRouter

    var body: some View {
        if vm.mayBeBlockedFromLocalNetwork {
            // Three empty sweeps in a row. The network being genuinely empty
            // looks identical, so this asks rather than accuses.
            ScrollView {
                VStack(spacing: Theme.Space.medium) {
                    PermissionCard(
                        title: "Nothing has answered",
                        message: "Yeelight lights are found by a message sent to the whole network, which macOS blocks unless the app is allowed to use the local network. If your lights are on and nothing appears, that permission is the usual reason.",
                        settings: PermissionCard.Pane.localNetwork,
                        alternative: "A light can also be added by its IP address, which needs no permission.")

                    HStack(spacing: Theme.Space.small) {
                        Button("Search again") { vm.rescan() }
                            .buttonStyle(.bordered)
                        Button("Add by IP") { router.page = .devices }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(Theme.Space.large)
            }
            .frame(minHeight: Panel.minBodyHeight, maxHeight: Panel.maxBodyHeight)
        } else {
            searching
        }
    }

    private var searching: some View {
        PanelMessage {
            if vm.isSearching {
                ProgressView()
                    .accessibilityLabel("Searching for devices")
                Text("Searching…").role(.body)
            } else {
                Image(systemName: "lightbulb.slash")
                    .font(.system(size: 28))
                    .foregroundColor(.secondary)
                Text("No lights found").role(.body)
                Text("Lights appear here as they answer discovery. One that discovery cannot reach can be added by IP.")
                    .role(.caption)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: Theme.Space.small) {
                Button("Search again") { vm.rescan() }
                    .buttonStyle(.bordered)
                Button("Add by IP") { router.page = .devices }
                    .buttonStyle(.bordered)
            }
        }
    }
}

/// The panel's one empty-state layout: a stack of things, centred, at a height
/// that does not make the window jump as it changes.
struct PanelMessage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: Theme.Space.medium) { content() }
            .padding(.horizontal, Theme.Space.large)
            .frame(maxWidth: .infinity)
            .frame(height: Panel.minBodyHeight)
    }
}
