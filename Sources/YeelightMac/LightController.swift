//
//  LightController.swift
//  YeelightMac
//

import Foundation
import Combine
import WidgetKit
import YeelightKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "LightController")

/// How the UI describes the connection. Raw values double as localization keys.
enum ConnectionStatus: String, CaseIterable {
    case disconnected = "Offline"
    case connecting = "Connecting..."
    case connected = "Connected"
    /// Dropped on its own and retrying. Distinct from `connecting`, which is a
    /// connection the user asked for.
    case reconnecting = "Reconnecting..."
    case error = "Error"

    /// `Text(String)` does not localize, so display text goes through here
    /// rather than reading `rawValue` directly.
    var localizedDescription: String {
        String(localized: String.LocalizationValue(rawValue))
    }
}

/// The SwiftUI-facing side of one device.
///
/// `YeelightKit` is deliberately free of any UI framework, so this is where the
/// actor's `AsyncStream` of state is mirrored into `@Published` properties. It
/// also flattens the library's optionals: the library says `nil` for "the device
/// never told us", while a slider needs a concrete number.
@MainActor
final class LightController: ObservableObject {

    /// Published because a hand-entered device learns what it can do only after
    /// connecting, and every capability-gated control reads this.
    @Published private(set) var device: YeelightDevice

    /// Called once a device that advertised nothing has been measured, so the
    /// result can be saved instead of relearned on every launch.
    var onCapabilitiesLearned: ((YeelightDevice) -> Void)?

    /// Called when the light goes from off to on — whether from this app or from
    /// its own button, as long as the app is running to hear about it. Daylight
    /// tracking uses it to catch the first switch-on of a day.
    var onSwitchedOn: (() -> Void)?

    /// Called when a colour or temperature is set by hand. Daylight tracking
    /// stands down when it hears this: a clock must not overwrite a choice
    /// somebody just made.
    var onColorSetByHand: (() -> Void)?

    @Published private(set) var status: ConnectionStatus = .disconnected
    /// True once the first state has been read, so the UI can avoid showing
    /// defaults as though they were the device's real state.
    @Published private(set) var stateLoaded = false
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []

    @Published private(set) var state = LightState()

    /// When the device will switch itself off, or `nil` when no timer is set.
    ///
    /// Derived from the device's `delayoff` rather than tracked here, because
    /// the countdown belongs to the device and keeps running with the app
    /// closed. Kept as an end date rather than the minutes it was read as, so
    /// the UI can count down on its own instead of asking the light every
    /// minute what is left.
    @Published private(set) var sleepTimerEnds: Date?

    /// A colour flow is running on the device.
    ///
    /// Read from the device rather than tracked locally: a flow outlives the
    /// connection that started it, so after a relaunch our own guess would be
    /// wrong while the light is still cycling.
    var isRunningEffect: Bool { state.isFlowing }

    /// `nonisolated` so the sleep path can reach it without the main actor —
    /// see ``switchOffBeforeSleep(main:background:timeout:)``.
    private nonisolated let connection: YeelightConnection
    private var stateTask: Task<Void, Never>?
    /// Held so tearing the controller down cannot leave a connect in flight that
    /// later reports success on a device the user has already switched away from.
    private var connectTask: Task<Void, Never>?
    private var linkTask: Task<Void, Never>?
    /// The tail of the command queue; see ``perform(_:)``.
    private var commandChain: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    /// Fields the user has just set, and until when they are protected from the
    /// device's echo. See ``hold(_:)``.
    private var held: [LightField: ContinuousClock.Instant] = [:]

    /// Long enough for a command to reach the light and be reported back,
    /// short enough that a change made elsewhere is not ignored for long.
    private static let optimisticWindow = Duration.seconds(3)

    /// What the widget was last told, so an unchanged state is not republished.
    private var lastPublishedToWidget: WidgetBridge.Snapshot?

    /// Matches the light to the screen. Owned here because it needs the same
    /// control connection — music mode's handshake goes over it.
    let ambient: AmbientSync

    /// Set while the user drags a slider, so incoming device state does not
    /// fight the gesture.
    var isUserEditing = false

    init(device: YeelightDevice) {
        self.device = device
        let connection = YeelightConnection(device: device)
        self.connection = connection
        let ambient = AmbientSync(device: device, connection: connection)
        self.ambient = ambient

        // Three things write the light's sections — a hand-picked colour, an
        // effect, and screen matching — and only one record of what they wrote
        // is worth keeping. The other two go through `ambient`, so its frames
        // are mirrored here rather than the UI having to ask both.
        //
        // Mirrored when a run ends rather than per frame: writing `state` five
        // times a second rebuilt every view observing this controller for as
        // long as an effect ran. While one runs, the light line reads the
        // frames from `ambient.frame` directly.
        ambient.$isRunning
            .removeDuplicates()
            .filter { !$0 }
            .sink { [weak self, weak ambient] _ in
                guard let self, let colors = ambient?.previewColors, !colors.isEmpty else { return }
                self.state.segmentColors = colors
            }
            .store(in: &cancellables)
    }

    deinit {
        linkTask?.cancel()
        stateTask?.cancel()
        let connection = self.connection
        Task { await connection.close() }
    }

    var supportsColorEffects: Bool { device.colorMethod != nil }

    // MARK: - What the main light can do
    //
    // The ambilight has been capability-gated since the hardening pass; the main
    // light never was, so a colour-temperature-only bar was offered controls it
    // rejects, and a colour bulb with no ambilight was offered no colour at all
    // — its picker lived in a section that device does not have.

    var mainSupportsBrightness: Bool { device.supports(.setBright) }
    var mainSupportsColorTemperature: Bool { device.supports(.setColorTemperature) }
    var mainSupportsColor: Bool { device.supports(.setRGB) || device.supports(.setHSV) }
    var hasBackgroundLight: Bool { device.support.isEmpty || device.hasBackgroundLight }

    // MARK: - Lifecycle

    func connect() {
        guard status != .connected, status != .connecting else { return }
        status = .connecting
        stateLoaded = false
        log("Connecting to \(device.host):\(device.port)…")

        observeLink()
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.connection.connect()
                guard !Task.isCancelled else { return }
                self.status = .connected
                self.log("Connected.")
                self.observeState()
                // Both paths read the same `get_prop`; a device that already
                // advertised its capabilities just skips the deriving.
                if self.device.support.isEmpty {
                    let learned = try await self.connection.learnCapabilities()
                    if !learned.isEmpty { self.adopt(learned) }
                } else {
                    try await self.connection.refreshState()
                }
                self.stateLoaded = true
            } catch {
                self.status = .error
                self.lastError = error.localizedDescription
                // The UI has to come out of its loading state either way.
                self.stateLoaded = true
                self.log("Connection failed: \(error.localizedDescription)", level: .error)
            }
        }
    }

    /// Closes the connection and gives the device's slot back.
    ///
    /// - Returns: once the socket is actually released. Callers that immediately
    ///   open another connection **must** await this: a device accepts four at
    ///   once, and switching without waiting holds two of them each time.
    func disconnect() async {
        // Before closing: music mode holds a second socket and leaves the device
        // not reporting state, and both outlive the connection if not stopped.
        ambient.stop()
        connectTask?.cancel()
        connectTask = nil
        stateTask?.cancel()
        stateTask = nil
        linkTask?.cancel()
        linkTask = nil
        commandChain?.cancel()
        commandChain = nil
        status = .disconnected
        await connection.close()
    }

    func refreshState() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.connection.refreshState()
                // Refresh has to be a genuine way out of the loading screen.
                // `connect()` returns early once the status is `.connected`, so
                // if the first read never completed nothing else clears this.
                self.stateLoaded = true
            } catch {
                self.report(error)
            }
        }
    }

    private func observeState() {
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            guard let self else { return }
            for await snapshot in await self.connection.states() {
                guard !Task.isCancelled else { return }
                self.apply(snapshot)
            }
        }
    }

    /// Mirrors the connection's own view of itself.
    ///
    /// Recovery happens inside the actor, so without this the UI reported
    /// "Connected" through every drop, backoff and final give-up, while each
    /// command failed silently.
    private func observeLink() {
        linkTask?.cancel()
        linkTask = Task { [weak self] in
            guard let self else { return }
            for await link in await self.connection.links() {
                guard !Task.isCancelled else { return }
                switch link {
                case .disconnected:
                    // `connect()` closes before opening, so a transient
                    // disconnected here would flicker the UI for no reason.
                    if self.status != .connecting { self.status = .disconnected }
                case .connecting:
                    self.status = .connecting
                case .connected:
                    self.status = .connected
                    self.lastError = nil
                case .reconnecting(let attempt, let total):
                    self.status = .reconnecting
                    self.log("Connection dropped; retrying (\(attempt)/\(total))…")
                case .failed(let reason):
                    self.status = .error
                    self.lastError = reason
                    self.log("Gave up reconnecting: \(reason)", level: .error)
                }
                self.publishToWidget()
            }
        }
    }

    /// Takes on a support list measured from the device.
    ///
    /// `AmbientSync` holds its own copy to decide which streaming channel it can
    /// use, so it has to be told too — otherwise a device measured as having no
    /// colour at all would still be offered screen matching.
    private func adopt(_ support: Set<String>) {
        var updated = device
        updated.support = support
        device = updated
        ambient.device = updated
        log("Measured \(support.count) capabilities from the device itself.")
        onCapabilitiesLearned?(updated)
    }

    private func apply(_ snapshot: YeelightState) {
        let now = ContinuousClock.now
        held = held.filter { $0.value > now }

        // A reported value that agrees with what we asked for means the change
        // landed, so the field can go back to following the device immediately
        // rather than waiting out the window.
        release(.isOn, if: snapshot.isOn == state.isOn)
        release(.brightness, if: snapshot.brightness == state.brightness)
        release(.colorTemperature, if: snapshot.colorTemperature == state.colorTemperature)
        release(.rgb, if: snapshot.rgb == state.rgb)
        release(.backgroundIsOn, if: snapshot.backgroundIsOn == state.backgroundIsOn)
        release(.backgroundBrightness, if: snapshot.backgroundBrightness == state.backgroundBrightness)
        release(.backgroundRGB, if: snapshot.backgroundRGB == state.backgroundRGB)

        // Read as minutes, held as a deadline. Zero is the device saying no
        // timer is running, which is a real answer and not "unknown".
        if let minutes = snapshot.sleepMinutesRemaining {
            sleepTimerEnds = minutes > 0 ? Date().addingTimeInterval(TimeInterval(minutes * 60)) : nil
        }

        let wasOn = state.isOn
        state = state.merging(snapshot, ignoringSliders: isUserEditing, holding: Set(held.keys))
        publishToWidget()

        // The device's own report, which is how a light switched on at the lamp
        // itself is noticed. Only while the app is running to hear it.
        if state.isOn, !wasOn { onSwitchedOn?() }
    }

    /// Protects a field the user just set from the device's own echo.
    ///
    /// Notifications carry the device's whole accumulated state, so one arriving
    /// for an unrelated property re-asserts the *old* value of everything else.
    /// Without this a toggle visibly springs back whenever anything else changes
    /// in the same moment.
    private func hold(_ field: LightField) {
        held[field] = .now + Self.optimisticWindow
    }

    private func release(_ field: LightField, if confirmed: Bool) {
        if confirmed { held[field] = nil }
    }

    // MARK: - Commands

    func setPower(_ on: Bool) {
        let wasOn = state.isOn
        state.isOn = on // optimistic, so the toggle does not lag the network
        hold(.isOn)
        publishToWidget()
        perform { try await $0.setPower(on) }
        if on, !wasOn { onSwitchedOn?() }
    }

    func setBrightness(_ value: Int) {
        state.brightness = value
        hold(.brightness)
        publishToWidget()
        perform { try await $0.setBrightness(value) }
    }

    func setColorTemperature(_ kelvin: Int) {
        state.colorTemperature = kelvin
        hold(.colorTemperature)
        onColorSetByHand?()
        perform { try await $0.setColorTemperature(kelvin) }
    }

    /// Sets the main light's colour, on devices whose main channel has one.
    func setColor(rgb: Int) {
        state.rgb = rgb
        hold(.rgb)
        onColorSetByHand?()
        perform { try await $0.setColor(rgb: rgb) }
    }

    /// The picker's own units, sent as the device prefers them.
    ///
    /// A picker works in hue and saturation, and `set_hsv` takes exactly that.
    /// Converting to RGB on the way out and back on the way in loses a little
    /// of both every time — visible as a colour that drifts slightly each time
    /// the picker is reopened. Devices without `set_hsv` still get RGB.
    func setColor(hue: Double, saturation: Double) {
        let rgb = ColorConversion.rgb(hue: hue, saturation: saturation)
        state.rgb = rgb
        hold(.rgb)
        onColorSetByHand?()

        guard device.supports(.setHSV) else {
            perform { try await $0.setColor(rgb: rgb) }
            return
        }
        let (h, s) = Self.degrees(hue: hue, saturation: saturation)
        perform { try await $0.setColor(hue: h, saturation: s) }
    }

    func setBackgroundColor(hue: Double, saturation: Double) {
        let rgb = ColorConversion.rgb(hue: hue, saturation: saturation)
        state.backgroundRGB = rgb
        hold(.backgroundRGB)
        onColorSetByHand?()

        guard device.supports(.backgroundSetHSV) else {
            perform { try await $0.setBackgroundColor(rgb: rgb) }
            return
        }
        let (h, s) = Self.degrees(hue: hue, saturation: saturation)
        perform { try await $0.setBackgroundColor(hue: h, saturation: s) }
    }

    /// The protocol's units: hue in whole degrees, saturation in per cent.
    ///
    /// 360 degrees is 0, not a value the device accepts — the range is 0...359
    /// and a picker dragged to the far right lands exactly there.
    static func degrees(hue: Double, saturation: Double) -> (hue: Int, saturation: Int) {
        let h = Int((min(1, max(0, hue)) * 360).rounded()) % 360
        let s = Int((min(1, max(0, saturation)) * 100).rounded())
        return (h, s)
    }

    func setBackgroundPower(_ on: Bool) {
        state.backgroundIsOn = on
        hold(.backgroundIsOn)
        perform { try await $0.setBackgroundPower(on) }
    }

    func setBackgroundBrightness(_ value: Int) {
        state.backgroundBrightness = value
        hold(.backgroundBrightness)
        perform { try await $0.setBackgroundBrightness(value) }
    }

    func setBackgroundColor(rgb: Int) {
        state.backgroundRGB = rgb
        hold(.backgroundRGB)
        onColorSetByHand?()
        perform { try await $0.setBackgroundColor(rgb: rgb) }
    }

    /// How many sections this light's colour can be set on, or `nil` for none.
    var segmentCount: Int? { ProductFacts.segmentCount(of: device) }

    /// Colours the light's sections by hand.
    ///
    /// Hand-picked colours are a *source*, in the same sense as screen matching
    /// and an effect: all three write `set_segment_rgb`, so whatever was
    /// animating has to be stopped first. A colour chosen against a running
    /// effect is overwritten within 60ms and disappears without a trace, which
    /// reads as the control being broken.
    func setSegmentColors(_ colors: [Int]) {
        ambient.stop()
        onColorSetByHand?()
        state.segmentColors = colors
        state.isFlowing = false

        // Segments are a colour command, and colour is refused while the
        // endpoint is off — the same rule that costs presets their brightness.
        // Which endpoint carries them is the one that carries colour at all.
        let usesBackground = device.colorMethod == .backgroundSetRGB
        if usesBackground {
            state.backgroundIsOn = true
            hold(.backgroundIsOn)
        } else {
            state.isOn = true
            hold(.isOn)
        }
        publishToWidget()

        perform { connection in
            if usesBackground {
                try await connection.setBackgroundPower(true)
            } else {
                try await connection.setPower(true)
            }
            try await connection.setSegmentColors(colors)
        }
    }

    // MARK: - Presets

    /// Applies a preset with as few commands as the device allows.
    ///
    /// The whole point is ordering. `set_bright` and `set_ct_abx` are refused
    /// while the light is off, and the individual command methods each start
    /// their own task, so sending power and brightness together is a race the
    /// brightness regularly loses. `set_scene` carries both in one request, and
    /// devices that do not advertise it get the same commands sequenced
    /// explicitly instead of fired in parallel.
    func apply(_ preset: Preset) {
        stopEffect()
        // A preset is a colour someone chose, even if they chose it last week.
        onColorSetByHand?()
        // A preset with section colours is a third writer of `set_segment_rgb`,
        // so screen matching has to go too — `stopEffect` only ends an effect.
        if preset.segments != nil, ambient.isRunning { ambient.stop() }

        state.isOn = true
        state.brightness = preset.main.brightness
        if let kelvin = preset.main.colorTemperature { state.colorTemperature = kelvin }

        switch preset.background {
        case .off:
            state.backgroundIsOn = false
        case .scene(let scene):
            state.backgroundIsOn = true
            state.backgroundBrightness = scene.brightness
            if case .color(let rgb, _) = scene { state.backgroundRGB = rgb }
        }
        if let segments = preset.segments, !segments.isEmpty {
            state.segmentColors = segments
            // Matches what the commands below actually do to the light.
            if device.colorMethod == .backgroundSetRGB {
                state.backgroundIsOn = true
                hold(.backgroundIsOn)
            }
        }
        publishToWidget()

        let device = self.device
        let segments = preset.segments
        perform { connection in
            try await Self.apply(preset.main, to: .main, on: connection, device: device)

            if device.hasBackgroundLight {
                switch preset.background {
                case .off:
                    try await connection.setBackgroundPower(false)
                case .scene(let scene):
                    try await Self.apply(scene, to: .background, on: connection, device: device)
                }
            }

            // Two commands, in this order, on purpose: nothing carries a scene
            // and section colours together, and colour sent to a light that is
            // still off is rejected. The `await` above is what makes the light
            // on by the time this arrives.
            if let segments, !segments.isEmpty, ProductFacts.segmentCount(of: device) != nil {
                // The endpoint carrying colour is powered on again here even
                // though the scene above already did it: a preset whose
                // background is off would otherwise have just switched off the
                // very endpoint these colours are for.
                if device.colorMethod == .backgroundSetRGB {
                    try await connection.setBackgroundPower(true)
                } else {
                    try await connection.setPower(true)
                }
                try await connection.setSegmentColors(segments)
            }
        }
    }

    /// Turns the light on and has it switch itself off after `minutes`.
    ///
    /// The countdown runs on the device, so it survives the app quitting or the
    /// Mac sleeping — which is the whole point of a sleep timer.
    func startSleepTimer(minutes: Int, brightness: Int? = nil) {
        let level = brightness ?? state.brightness
        state.isOn = true
        state.brightness = level
        // Optimistic: the device only reports `delayoff` when it next tells us
        // something, and a timer that shows nothing looks like it failed.
        sleepTimerEnds = Date().addingTimeInterval(TimeInterval(minutes * 60))
        publishToWidget()

        perform { try await $0.setScene(.autoDelayOff(brightness: level, minutes: minutes)) }
    }

    /// Whether the device can run a sleep timer for us.
    var supportsSleepTimer: Bool { device.supports(.setScene) }

    private enum Endpoint { case main, background }

    /// One scene, or the ordered fallback for devices without `set_scene`.
    private static func apply(
        _ scene: LightScene,
        to endpoint: Endpoint,
        on connection: YeelightConnection,
        device: YeelightDevice
    ) async throws {
        let method: YeelightMethod = endpoint == .main ? .setScene : .backgroundSetScene
        if device.supports(method) {
            switch endpoint {
            case .main: try await connection.setScene(scene)
            case .background: try await connection.setBackgroundScene(scene)
            }
            return
        }

        // No `set_scene` here. Power on first and *wait* for it, so the
        // adjustments that follow reach a light that is already on.
        switch endpoint {
        case .main: try await connection.setPower(true)
        case .background: try await connection.setBackgroundPower(true)
        }

        switch scene {
        case .colorTemperature(let kelvin, let brightness):
            if endpoint == .main {
                try await connection.setColorTemperature(kelvin)
                try await connection.setBrightness(brightness)
            } else {
                try await connection.setBackgroundBrightness(brightness)
            }
        case .color(let rgb, let brightness):
            if endpoint == .main {
                try await connection.setColor(rgb: rgb)
                try await connection.setBrightness(brightness)
            } else {
                try await connection.setBackgroundColor(rgb: rgb)
                try await connection.setBackgroundBrightness(brightness)
            }
        case .hsv, .autoDelayOff:
            // Nothing in the shipped presets uses these, and faking them with
            // separate commands would be guesswork.
            throw YeelightError.unsupportedMethod(method)
        }
    }

    // MARK: - Effects

    /// Effects are handed to the device as a colour flow rather than stepped
    /// from here: one command instead of one per frame, so the 60-per-minute
    /// quota stops mattering and the flow survives the app quitting.
    func startEffect(_ flow: ColorFlow) {
        // Two things writing colours to one light is the bug this project has
        // already paid for, so handing the light to the device ends ours.
        if ambient.isPlayingEffect { ambient.stop() }

        // Optimistic so the indicator responds at once; the device's own
        // `flowing` property corrects it on the next notification.
        state.isFlowing = true

        // Which engine runs the flow depends on what the flow asks for, so the
        // light being powered on has to be worked out the same way — powering
        // on the wrong one leaves the flow refused and the room dark.
        let endpointIsBackground = device.endpoint(for: flow) == .background
        if endpointIsBackground { state.backgroundIsOn = true } else { state.isOn = true }
        publishToWidget()

        perform { connection in
            // A flow is a colour command, and the device refuses colour while the
            // endpoint is off. Powering on first *and waiting for it* is the
            // difference between the effect running and doing nothing at all —
            // issuing the two as separate calls makes them race.
            if endpointIsBackground {
                try await connection.setBackgroundPower(true)
            } else {
                try await connection.setPower(true)
            }
            try await connection.startOnAvailableEndpoint(flow)
        }
    }

    func stopEffect() {
        // Ours and the device's are both "an effect" to whoever is looking at
        // the light, so one stop ends whichever is running.
        if ambient.isPlayingEffect { ambient.stop() }
        state.isFlowing = false
        perform { try await $0.stopFlowOnAvailableEndpoint() }
    }

    // MARK: - Helpers

    /// Runs a command after every command already issued.
    ///
    /// Each call used to start its own unstructured task, so two commands from
    /// one user action raced — and the device rejects brightness and colour
    /// while the light is still off, so the loser was silently dropped. Presets
    /// dodged this by moving to `set_scene`, but every other caller still had it.
    ///
    /// Chaining onto the previous task is enough: the ordering only has to hold
    /// per device, which is also the unit the protocol constrains — one
    /// connection, sixty commands a minute. A command that stalls delays the
    /// ones behind it, which is why `send` has a timeout.
    private func perform(_ command: @escaping @Sendable (YeelightConnection) async throws -> Void) {
        let previous = commandChain
        commandChain = Task { [weak self, connection] in
            _ = await previous?.result
            guard !Task.isCancelled else { return }
            do {
                try await command(connection)
            } catch {
                await self?.report(error)
            }
        }
    }

    /// Switches the light off and *waits* for the device, blocking the caller.
    ///
    /// The ordinary path cannot do this job. `perform` starts a task and
    /// returns, and a machine going to sleep suspends before that task reaches
    /// the socket — the light stays on all night while the log says it was
    /// switched off. macOS does wait for `willSleepNotification` handlers to
    /// return, so blocking briefly inside one is the sanctioned way to get a
    /// last command out.
    ///
    /// Deliberately outside the command chain and off the main actor: the chain
    /// hops through the main actor, and blocking the main thread while waiting
    /// for it would deadlock rather than delay.
    nonisolated func switchOffBeforeSleep(main: Bool, background: Bool,
                                          timeout: TimeInterval) {
        let connection = self.connection
        let finished = DispatchSemaphore(value: 0)

        Task.detached {
            if main { try? await connection.setPower(false) }
            if background { try? await connection.setBackgroundPower(false) }
            finished.signal()
        }

        // A light that does not answer must not hold up the machine's sleep.
        _ = finished.wait(timeout: .now() + timeout)
    }

    /// Closes the connection and waits for it, blocking the caller.
    ///
    /// For quitting and for going to sleep. The device accepts four connections
    /// at once and only takes one back when the socket is really closed — a
    /// process that exits without closing leaves a slot held until the device
    /// times it out, and four of those make the light look dead. Same shape and
    /// same reasoning as ``switchOffBeforeSleep(main:background:timeout:)``.
    nonisolated func releaseConnection(timeout: TimeInterval) {
        let connection = self.connection
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            await connection.close()
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + timeout)
    }

    private func report(_ error: Error) {
        lastError = error.localizedDescription
        log("Command failed: \(error.localizedDescription)", level: .error)
    }

    private func log(_ message: String, level: OSLogType = .debug) {
        logger.log(level: level, "\(message, privacy: .public)")
        logs.append("[\(Date().formatted(date: .omitted, time: .standard))] \(message)")
        if logs.count > 100 { logs.removeFirst() }
    }

    /// Publishes to the widget, but only when it would show something different.
    ///
    /// This is called from every device notification, and a light being streamed
    /// to reports several times a second — each one previously meant a write and
    /// an XPC reload on the main actor, for a widget that displays power and
    /// brightness and is throttled by the system anyway.
    private func publishToWidget() {
        let snapshot = WidgetBridge.Snapshot(isOn: state.isOn,
                                             brightness: state.brightness,
                                             deviceName: device.title,
                                             isConnected: status == .connected)
        guard snapshot != lastPublishedToWidget else { return }
        lastPublishedToWidget = snapshot

        WidgetBridge.write(isOn: snapshot.isOn,
                           brightness: snapshot.brightness,
                           deviceName: snapshot.deviceName,
                           isConnected: snapshot.isConnected)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// A value the user can set directly, and which the device echoes back.
enum LightField: Hashable {
    case isOn
    case brightness
    case colorTemperature
    case rgb
    case backgroundIsOn
    case backgroundBrightness
    case backgroundRGB
}

/// The concrete values the controls bind to.
///
/// Separate from `YeelightKit.YeelightState` because that one is honest about
/// what the device did and did not report, whereas a slider needs a number.
struct LightState: Equatable {
    var isOn = false
    var brightness = 50
    var colorTemperature = 4000
    /// The main light's colour, for devices whose main channel is RGB. `nil`
    /// until the device reports one — a colour-temperature light never will.
    var rgb: Int?
    var backgroundIsOn = false
    var backgroundBrightness = 50
    var backgroundRGB: Int?
    var isFlowing = false

    /// The colours the light's sections were last sent, whether by hand, by an
    /// effect or by screen matching. One entry means the whole light.
    ///
    /// Never reported by the device — there is no `get_prop` for it — so this is
    /// the app's own memory and empty until something sets a section.
    var segmentColors: [Int] = []

    /// Takes whatever the device reported, but leaves alone the values a slider
    /// owns while the user is dragging, and any field in `holding`.
    ///
    /// `holding` is what stops a freshly flipped switch snapping back. The
    /// device publishes its whole accumulated state on every notification, so a
    /// brightness change arriving between "turn on" and the device noticing it
    /// carries the *old* power value and overwrites the new one.
    func merging(_ snapshot: YeelightState,
                 ignoringSliders: Bool,
                 holding: Set<LightField> = []) -> LightState {
        var result = self
        if let value = snapshot.isOn, !holding.contains(.isOn) { result.isOn = value }
        if let value = snapshot.backgroundIsOn, !holding.contains(.backgroundIsOn) {
            result.backgroundIsOn = value
        }
        if let value = snapshot.backgroundRGB, !holding.contains(.backgroundRGB) {
            result.backgroundRGB = value
        }
        // Either engine may be the one animating — a colour flow goes to the
        // background light, a candle to the main one — so a flow is running if
        // *either* says so. Preferring one engine's answer showed a running
        // candle as stopped.
        let flowing = [snapshot.isFlowing, snapshot.backgroundIsFlowing].compactMap { $0 }
        if !flowing.isEmpty { result.isFlowing = flowing.contains(true) }

        guard !ignoringSliders else { return result }
        if let value = snapshot.brightness, !holding.contains(.brightness) {
            result.brightness = value
        }
        if let value = snapshot.colorTemperature, !holding.contains(.colorTemperature) {
            result.colorTemperature = value
        }
        if let value = snapshot.rgb, !holding.contains(.rgb) {
            result.rgb = value
        }
        if let value = snapshot.backgroundBrightness, !holding.contains(.backgroundBrightness) {
            result.backgroundBrightness = value
        }
        return result
    }
}
