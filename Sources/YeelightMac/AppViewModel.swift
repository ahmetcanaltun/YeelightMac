//
//  AppViewModel.swift
//  YeelightMac
//

import SwiftUI
import Combine
import WidgetKit
import YeelightKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "AppViewModel")

extension YeelightDevice {
    /// Whether a rediscovered device differs in any way a view would render.
    ///
    /// `YeelightDevice`'s own `==` compares ids only, and `lastSeen` changes on
    /// every sweep, so neither can answer "is it worth republishing this?".
    /// Nothing reads `lastSeen` today; when stale-device cleanup arrives it will
    /// need a home outside the published array.
    func differsInPresentation(from other: YeelightDevice) -> Bool {
        name != other.name
            || model != other.model
            || firmwareVersion != other.firmwareVersion
            || port != other.port
            || support != other.support
    }
}

@MainActor
final class AppViewModel: ObservableObject {

    @Published private(set) var devices: [YeelightDevice] = []
    @Published private(set) var controller: LightController?
    @Published private(set) var selectedDevice: YeelightDevice?
    @Published private(set) var isSearching = true

    /// Discovery has come back empty enough times to be worth explaining.
    ///
    /// There is no API that answers "was I refused the local network?" — a
    /// denial looks exactly like an empty network. So the test is behavioural:
    /// three sweeps in a row, with nothing saved from a previous launch either.
    /// One empty sweep is a light that is unplugged; three is a pattern.
    @Published private(set) var mayBeBlockedFromLocalNetwork = false

    /// Consecutive sweeps that found nothing at all.
    private var emptySweeps = 0
    private static let emptySweepsBeforeAsking = 3

    private let lastDeviceIPKey = "lastDeviceIP"
    private let savedDevicesKey = "savedDevices"

    private let discovery = YeelightDiscovery()
    private var retryTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init() {
        // Devices come from discovery or the manual IP field; nothing is seeded.
        loadSavedDevices()

        let saved = UserDefaults.standard.string(forKey: lastDeviceIPKey)
        if AppSettings.shared.connectOnLaunch,
           let device = devices.first(where: { $0.host == saved }) ?? devices.first {
            select(device)
        }

        isSearching = devices.isEmpty
        startDiscoveryLoop()
        observeWidgetIntents()
        observeSleep()
        observeTermination()
        observeDaylightSetting()
        observeGlobalHotkeysSetting()
    }

    deinit {
        retryTask?.cancel()
        for observer in widgetObservers { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    // MARK: - Discovery

    private func startDiscoveryLoop() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanOnce()
                try? await Task.sleep(for: .seconds(self?.sweepInterval ?? 60))
            }
        }
    }

    /// How long to wait before the next sweep.
    ///
    /// A sweep is expensive — it blocks while listening on every interface — so
    /// the cadence matters. In particular `.connecting` gets the slow beat: a
    /// new connection is at its most fragile precisely then, and sweeping hard
    /// while it waits for its first reply is what made device switching hang.
    private var sweepInterval: Int {
        switch controller?.status {
        case .none: return 5            // nothing found yet, keep looking
        // `.reconnecting` gets the slow beat for the same reason `.connecting`
        // does: the connection is at its most fragile precisely then.
        case .connected, .connecting, .reconnecting: return 60
        case .disconnected, .error: return 15
        }
    }

    /// One discovery sweep. Rediscovering a known device refreshes what it
    /// reports rather than duplicating it.
    private func scanOnce() async {
        var changed = false
        var answered = 0
        for await device in discovery.devices() {
            answered += 1
            if let index = devices.firstIndex(where: { $0.host == device.host }) {
                // Rewriting an unchanged device still fires `objectWillChange`,
                // and the whole `Scene` depends on this object — so a sweep that
                // found nothing new would rebuild the menu bar item every few
                // seconds. `lastSeen` differs on every single sweep by design,
                // which is exactly why it cannot take part in this decision.
                guard devices[index].differsInPresentation(from: device) else { continue }
                devices[index] = device
                changed = true
            } else {
                logger.info("Found \(device.displayName) at \(device.host)")
                devices.append(device)
                changed = true
            }
        }
        if isSearching { isSearching = false }
        if changed { saveDevices() }

        // Only counted while there is nothing to show. A saved device that
        // happens not to answer says nothing about whether we may look.
        if answered == 0, devices.isEmpty {
            emptySweeps += 1
            mayBeBlockedFromLocalNetwork = emptySweeps >= Self.emptySweepsBeforeAsking
        } else {
            emptySweeps = 0
            mayBeBlockedFromLocalNetwork = false
        }

        // Only picks a device on its own when the user has asked it to. Off, the
        // app waits: connecting to a light is not a free act — it takes one of
        // the four slots the device has.
        if AppSettings.shared.connectOnLaunch, selectedDevice == nil, let first = devices.first {
            let saved = UserDefaults.standard.string(forKey: lastDeviceIPKey)
            select(devices.first { $0.host == saved } ?? first)
        }
    }

    func rescan() {
        let previous = controller
        selectedDevice = nil
        controller = nil
        devices.removeAll()
        isSearching = true
        // A rescan is the user asking again; three fresh sweeps decide anew.
        emptySweeps = 0
        mayBeBlockedFromLocalNetwork = false
        Task {
            await previous?.disconnect()
            startDiscoveryLoop()
        }
    }

    // MARK: - Selection

    func select(_ device: YeelightDevice) {
        guard device.host != selectedDevice?.host || controller == nil else { return }

        let previous = controller
        selectedDevice = device
        UserDefaults.standard.set(device.host, forKey: lastDeviceIPKey)

        let controller = LightController(device: device)
        controller.onCapabilitiesLearned = { [weak self] measured in self?.adopt(measured) }
        controller.onSwitchedOn = { [weak self] in self?.daylight.lightSwitchedOn() }
        controller.onColorSetByHand = { [weak self] in self?.daylight.colorSetByHand() }
        self.controller = controller
        daylight.follow(controller)

        Task {
            // The device allows four connections at once and only hands a slot
            // back when the socket is really closed. Opening the next connection
            // before the previous one is released costs two slots per switch,
            // which is how both lights ended up refusing to answer at all.
            await previous?.disconnect()
            controller.connect()
        }
        logger.info("Selected \(device.displayName)")
    }

    func connectManually(to address: String) {
        let host = address.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }

        // A hand-entered device advertises no capabilities, so its empty support
        // set is read as "unknown" and nothing is ruled out in the UI.
        let device = YeelightDevice(id: host, host: host)
        if !devices.contains(where: { $0.host == host }) {
            devices.append(device)
            saveDevices()
        }
        select(device)

        // Then ask it what it is. A device answers a search aimed straight at it
        // just as it answers the broadcast, and that answer is the only place a
        // real capability list exists. If it stays silent the controller falls
        // back to measuring the device through `get_prop` once connected.
        Task { [weak self] in
            guard let described = await self?.discovery.probe(host: host) else { return }
            self?.adopt(described, replacingLiveController: true)
        }
    }

    /// Takes on what was learned about a device, whether it described itself or
    /// had to be measured, and remembers it so the next launch starts informed.
    ///
    /// - Parameter replacingLiveController: whether a controller already running
    ///   on the old, blanker device should be rebuilt on this one. True only for
    ///   a device's own advertisement, which beats anything measured: it is the
    ///   only source for `set_segment_rgb`, which no measurement can recover.
    ///   A measurement arrives *from* the live controller, so rebuilding on it
    ///   would only reconnect for nothing.
    private func adopt(_ device: YeelightDevice, replacingLiveController: Bool = false) {
        guard let index = devices.firstIndex(where: { $0.host == device.host }) else { return }
        guard devices[index].differsInPresentation(from: device) else { return }

        devices[index] = device
        saveDevices()
        logger.info("Learned capabilities for \(device.displayName): \(device.support.count) methods")

        guard replacingLiveController, selectedDevice?.host == device.host else { return }
        // `select` ignores a device that is already selected, so the selection
        // has to be dropped for the new capabilities to take effect.
        selectedDevice = nil
        select(device)
    }

    func remove(_ device: YeelightDevice) {
        devices.removeAll { $0.host == device.host }
        if selectedDevice?.host == device.host {
            let previous = controller
            controller = nil
            selectedDevice = nil
            let next = devices.first
            Task {
                await previous?.disconnect()
                if let next { select(next) }
            }
        }
        saveDevices()
        logger.info("Removed \(device.displayName)")
    }

    // MARK: - Persistence

    private func loadSavedDevices() {
        guard let data = UserDefaults.standard.data(forKey: savedDevicesKey),
              let saved = try? JSONDecoder().decode([YeelightDevice].self, from: data) else {
            return
        }
        devices = saved
        logger.debug("Loaded \(saved.count) saved devices")
    }

    private func saveDevices() {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        UserDefaults.standard.set(data, forKey: savedDevicesKey)
    }

    // MARK: - Sleep

    /// What was on when the Mac went to sleep, so waking restores that and not
    /// more. A light deliberately left off must not come on because the Mac did.
    private struct WasOn {
        let main: Bool
        let background: Bool
    }

    private var sleepWatcher: SleepWatcher?
    private var wasOnBeforeSleep: WasOn?

    /// Keeps the light on the time of day. Owned here rather than by the
    /// controller because it outlives a device switch.
    let daylight = DaylightTracker()

    /// How long to wait after waking before speaking to the light.
    ///
    /// The connection does not survive a sleep, and the Wi-Fi interface is
    /// usually still coming back when `didWake` arrives. Commands sent into that
    /// gap fail, and the reconnect they race is the one that would have carried
    /// them.
    private static let wakeSettlingTime = Duration.seconds(3)

    /// How long waking waits for the reconnect before giving up on restoring.
    /// Room for the connect's own four-second deadline several times over,
    /// on a Wi-Fi that is still rejoining.
    private static let wakeConnectTimeout = Duration.seconds(15)

    /// How long the machine's sleep may be held up waiting for the light to
    /// answer. Long enough for a command on a local network, short enough that
    /// a light which has been unplugged does not delay anything anyone notices.
    private static let sleepCommandTimeout: TimeInterval = 1.5

    /// Starts and stops the daylight timer with its setting, so switching it on
    /// takes effect now rather than at the next launch.
    private func observeDaylightSetting() {
        AppSettings.shared.$followDaylight
            .sink { [weak self] following in
                following == true ? self?.daylight.start() : self?.daylight.stop()
            }
            .store(in: &cancellables)
    }

    // MARK: - Global hotkeys

    private var globalHotkeys: GlobalHotkeys?

    /// Starts and stops the chord with its setting, so turning it off actually
    /// releases the monitors rather than leaving them listening unused.
    private func observeGlobalHotkeysSetting() {
        AppSettings.shared.$globalHotkeysEnabled
            .sink { [weak self] enabled in
                enabled == true ? self?.startGlobalHotkeys() : self?.stopGlobalHotkeys()
            }
            .store(in: &cancellables)
    }

    private func startGlobalHotkeys() {
        globalHotkeys = GlobalHotkeys(
            onTogglePower: { [weak self] in
                guard let controller = self?.controller else { return }
                controller.setPower(!controller.state.isOn)
            },
            onBrightnessUp: { [weak self] in self?.stepBrightness(by: 10) },
            onBrightnessDown: { [weak self] in self?.stepBrightness(by: -10) },
            onReplayLastEffect: { [weak self] in
                guard let ambient = self?.controller?.ambient, ambient.canRunEffects else { return }
                ambient.play(ambient.effect)
            }
        )
    }

    private func stopGlobalHotkeys() { globalHotkeys = nil }

    private func stepBrightness(by delta: Int) {
        guard let controller, controller.mainSupportsBrightness, controller.state.isOn else { return }
        let value = min(100, max(1, controller.state.brightness + delta))
        // Held at the end of the range, the key repeat keeps asking for 100.
        guard value != controller.state.brightness else { return }
        // Paced like a slider's keyboard steps: a held chord repeats far faster
        // than the device's sixty commands a minute.
        controller.setBrightness(value, pacing: .step)
    }

    /// Hands the device's connection slot back on the way out.
    ///
    /// A device accepts four connections and only takes one back when the socket
    /// is really closed. A process that exits without closing leaves the slot
    /// held until the device times it out, and four of those in a row — which is
    /// an ordinary afternoon of building and relaunching — make the light look
    /// dead.
    private func observeTermination() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.widgetSubscription?.cancel()
                Self.publishWidget(.offline)
                self?.controller?.releaseConnection(timeout: Self.sleepCommandTimeout)
            }
        }
    }

    private func observeSleep() {
        sleepWatcher = SleepWatcher(
            onSleep: { [weak self] in self?.lightsOutForSleep() },
            onWake: { [weak self] in self?.restoreAfterWake() }
        )
    }

    private func lightsOutForSleep() {
        guard AppSettings.shared.followSleep, let controller else { return }

        let state = WasOn(main: controller.state.isOn,
                          background: controller.state.backgroundIsOn)
        guard state.main || state.background else {
            wasOnBeforeSleep = nil
            return
        }

        wasOnBeforeSleep = state
        // Optimistic, so the panel is right if it is looked at before the light
        // is reached — and so waking has something to compare against.
        if state.main { controller.setPower(false) }
        if state.background { controller.setBackgroundPower(false) }

        // Then the same commands again, blocking, because the ones above will
        // not arrive: the machine suspends long before an unstructured task
        // reaches the socket. This is the pair that actually switches the light
        // off, and two `set_power off` in a row cost nothing.
        controller.switchOffBeforeSleep(main: state.main,
                                        background: state.background,
                                        timeout: Self.sleepCommandTimeout)

        // And hand the slot back. The socket does not survive the sleep anyway,
        // and one left unclosed is one of the device's four held by nothing
        // until it times out. Waking reconnects.
        controller.releaseConnection(timeout: Self.sleepCommandTimeout)
        logger.info("Light off: the Mac went to sleep")
    }

    /// Reconnects, then puts back whatever was on.
    ///
    /// The connection never survives sleep — the socket is gone and the Wi-Fi
    /// interface is still coming back — so the reconnect is not conditional on
    /// the sleep setting. Without it the app sat there disconnected until
    /// something else prodded it, which is what "I woke the Mac and could not
    /// control the light" was.
    private func restoreAfterWake() {
        let restore = wasOnBeforeSleep
        wasOnBeforeSleep = nil

        Task { [weak self] in
            try? await Task.sleep(for: Self.wakeSettlingTime)
            guard let self, let controller = self.controller else { return }

            if controller.status != .connected {
                // Closed first: the old socket still counts against the
                // device's four, and a reconnect that does not release it
                // spends a slot on nothing.
                await controller.disconnect()
                controller.connect()
                // Waited for rather than guessed at: a fixed pause was too
                // short on a slow Wi-Fi rejoin, so the restore went to a light
                // still connecting and was lost, and needlessly long otherwise.
                let connected = await Self.waitUntilConnected(controller, timeout: Self.wakeConnectTimeout)
                guard connected else {
                    // Queuing power commands on a connection that is not
                    // there only turns them into error banners. The retry
                    // schedule keeps trying; the light stays as sleep left it.
                    if AppSettings.shared.followSleep, restore != nil {
                        logger.warning("Light not reachable after waking; not restoring it")
                    }
                    return
                }
            }

            guard AppSettings.shared.followSleep, let restore else { return }
            if restore.main { controller.setPower(true) }
            if restore.background { controller.setBackgroundPower(true) }
            logger.info("Light restored after waking")
        }
    }

    /// Returns `true` once `controller` reports `.connected`, or `false` after
    /// `timeout`, whichever comes first.
    ///
    /// `$status` publishes its current value on subscription, so a connect
    /// that finished before this started is seen at once rather than waited
    /// out. Whichever child finishes first cancels the other, which is what
    /// ends the otherwise endless `values` sequence.
    private static func waitUntilConnected(_ controller: LightController, timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { @MainActor in
                for await status in controller.$status.values where status == .connected {
                    return true
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let connected = await group.next() ?? false
            group.cancelAll()
            return connected
        }
    }

    // MARK: - Widget

    private var widgetSubscription: AnyCancellable?
    private var widgetObservers: [NSObjectProtocol] = []

    private static func publishWidget(_ snapshot: WidgetBridge.Snapshot) {
        WidgetBridge.write(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.kind)
    }

    private func observeWidgetIntents() {
        // Only the selected controller can update the desktop. In particular,
        // disconnecting the previous one must not overwrite the new light.
        widgetSubscription = $controller
            .map { controller -> AnyPublisher<WidgetBridge.Snapshot, Never> in
                guard let controller else { return Just(.offline).eraseToAnyPublisher() }
                // A per-selection token keeps LAN identifiers out of distributed
                // notifications and invalidates controls after a relaunch.
                let selectionID = UUID().uuidString
                return Publishers.CombineLatest4(controller.$device, controller.$state,
                                                 controller.$status, controller.$stateLoaded)
                    .map { device, state, status, loaded in
                        WidgetBridge.Snapshot(isOn: state.isOn, brightness: state.brightness,
                            deviceName: device.title, isConnected: status == .connected && loaded,
                            deviceID: selectionID, supportsBrightness: device.supports(.setBright),
                            isLightBar: ProductFacts.usesMonitorLightIcon(for: device))
                    }
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .sink { Self.publishWidget($0) }

        let center = DistributedNotificationCenter.default()
        widgetObservers = WidgetBridge.Action.allCases.map { action in
            center.addObserver(forName: action.notification, object: nil, queue: .main) { [weak self] note in
                guard let target = note.object as? String else { return }
                MainActor.assumeIsolated {
                    guard let self, let controller = self.controller,
                          controller.status == .connected,
                          controller.stateLoaded, WidgetBridge.read().allows(action, target: target)
                    else { return }
                    switch action {
                    case .toggle: controller.setPower(!controller.state.isOn)
                    case .brighter: self.stepBrightness(by: 10)
                    case .dimmer: self.stepBrightness(by: -10)
                    }
                }
            }
        }
    }
}
