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
    /// The next attempt at a light that could not be reached. One at most: two
    /// would each spend one of the device's four slots. See ``scheduleRetry()``.
    private var retryTask: Task<Void, Never>?
    private var retrySchedule = RetrySchedule()
    /// Takes `lastError` down again; see ``showError(_:)``.
    private var errorClearTask: Task<Void, Never>?

    /// How long a failed command's message stays up. Long enough to be read,
    /// short enough that one timeout does not sit there for the whole session.
    private static let errorDisplayTime = Duration.seconds(6)
    private var cancellables: Set<AnyCancellable> = []

    /// Fields the user has just set, and until when they are protected from the
    /// device's echo. See ``hold(_:)``.
    private var held: [LightField: ContinuousClock.Instant] = [:]

    /// Long enough for a command to reach the light and be reported back,
    /// short enough that a change made elsewhere is not ignored for long.
    private static let optimisticWindow = Duration.seconds(3)

    /// One per slider-driven field, for each field's own interval and fade.
    /// See ``pace(_:_:pacing:canSend:send:)``.
    private var pacers: [LightField: CommandPacer] = [:]
    /// One for all of them: every field travels over the same connection, and
    /// the device's quota is counted per connection, not per property.
    private var liveBudget = CommandBudget(minGap: LightController.liveGap)
    /// See ``CommandBudget/minGap``: what a `lamp15` survives over TCP.
    private static let liveGap = Duration.seconds(1)
    /// The send waiting for its pacer's next opening, at most one per field.
    private var trailingSends: [LightField: Task<Void, Never>] = [:]
    /// The release a key-driven change is waiting for; see ``Pacing/step``.
    private var settleSends: [LightField: Task<Void, Never>] = [:]
    /// The live value each field has waiting in the command queue, read when
    /// the command actually runs; see ``enqueueLive(_:value:fade:send:)``.
    private var queuedLive: [LightField: (value: Int, fade: Int)] = [:]
    /// Values kept but not sent because their light was off, oldest first,
    /// with what sends them; see ``sendGated(main:)``.
    private var gated: [(field: LightField, value: Int,
                         command: @Sendable (YeelightConnection) async throws -> Void)] = []

    /// Everything on this connection in one minute, screen matching's own
    /// sends included, that user values may not push past while it streams.
    /// Below the device's sixty, for the state reads that share it.
    private static let streamingConnectionCap = 55

    /// How long after the last key press a stepped value counts as let go.
    private static let stepSettleTime = Duration.milliseconds(300)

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
        // Screen matching over the control connection spends the same quota
        // as the sliders, so it is counted in the same place.
        ambient.onControlSend = { [weak self] in
            self?.liveBudget.record(at: .now)
        }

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
        trailingSends.values.forEach { $0.cancel() }
        settleSends.values.forEach { $0.cancel() }
        linkTask?.cancel()
        stateTask?.cancel()
        // A retry outliving its controller would reconnect a device the user
        // has already switched away from, holding a slot nothing can release.
        retryTask?.cancel()
        errorClearTask?.cancel()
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

    /// Connects at somebody's request — the Retry button, waking, choosing
    /// the device. Starts the backoff from its shortest wait again: a person
    /// asking is new information, not the next failure in a series.
    func connect() {
        guard status != .connected, status != .connecting else { return }
        retrySchedule.reset()
        startConnecting()
    }

    private func startConnecting() {
        guard status != .connected, status != .connecting else { return }
        // An attempt made now supersedes one waiting to be made later — the
        // Retry button, or waking from sleep, while a retry is pending.
        retryTask?.cancel()
        retryTask = nil
        status = .connecting
        stateLoaded = false
        log("Connecting to \(device.host):\(device.port)…")

        observeLink()
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                do {
                    try await self.connection.connect()
                } catch {
                    // Cancelled means `disconnect()` closed the socket under
                    // us: that is the user's choice, not a light to chase.
                    guard !Task.isCancelled else { return }
                    self.status = .error
                    self.showError(error.localizedDescription)
                    self.stateLoaded = true
                    self.log("Connection failed: \(error.localizedDescription)", level: .error)
                    self.scheduleRetry()
                    return
                }
                guard !Task.isCancelled else { return }
                self.status = .connected
                self.retrySchedule.reset()
                self.log("Connected.")
                self.observeState()
                try await self.loadInitialState()
            } catch {
                // Connected, but the first read failed. The link is up, so
                // this is not an error screen: the panel keeps showing it is
                // loading, with Refresh, while the read is tried again.
                guard !Task.isCancelled else { return }
                self.showError(error.localizedDescription)
                self.log("Reading the light failed: \(error.localizedDescription)", level: .error)
                self.scheduleReadRetry()
            }
        }
    }

    /// The first `get_prop` after connecting. Both paths read the same one; a
    /// device that already advertised its capabilities just skips deriving.
    private func loadInitialState() async throws {
        if device.support.isEmpty {
            let learned = try await connection.learnCapabilities()
            if !learned.isEmpty { adopt(learned) }
        } else {
            try await connection.refreshState()
        }
        stateLoaded = true
    }

    /// Reads the light again later, on the same backoff as reconnecting.
    ///
    /// Held in `retryTask`, so whatever cancels a pending reconnect — a manual
    /// connect, disconnecting, sleep — cancels this too. A link that went down
    /// meanwhile is handed to ``scheduleRetry()``; one still recovering inside
    /// the actor is simply waited for.
    private func scheduleReadRetry() {
        guard retryTask == nil else { return }
        let delay = retrySchedule.next()
        log("Reading again in \(delay.components.seconds) s.")
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            guard !self.stateLoaded else { return }
            switch self.status {
            case .connected:
                do {
                    try await self.loadInitialState()
                    guard !Task.isCancelled else { return }
                    self.retrySchedule.reset()
                    self.clearError()
                } catch {
                    guard !Task.isCancelled else { return }
                    self.showError(error.localizedDescription)
                    self.log("Reading the light failed: \(error.localizedDescription)", level: .error)
                    self.scheduleReadRetry()
                }
            case .connecting, .reconnecting:
                self.scheduleReadRetry()
            case .error, .disconnected:
                self.scheduleRetry()
            }
        }
    }

    /// Tries the light again later, waiting longer each time it stays away.
    ///
    /// Without this a light that was unplugged when the app started stayed
    /// dead until somebody clicked Retry — discovery only picks a device when
    /// none is selected, and this one already was.
    ///
    /// The failed socket is closed before the next attempt rather than left to
    /// `connect()` to replace: it is the difference between one slot in use and
    /// two, on a device that has four.
    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delay = retrySchedule.next()
        log("Trying again in \(delay.components.seconds) s.")
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard self.status != .connected else {
                self.retryTask = nil
                return
            }
            await self.connection.close()
            guard !Task.isCancelled else { return }
            // Cleared before `connect()`, which cancels whatever is pending —
            // this task included, if it were still recorded.
            self.retryTask = nil
            // Forced, because a late link event can leave the status reading
            // `.connecting` for an attempt that has already failed, and
            // `connect()` would take that as one still in flight.
            self.status = .disconnected
            self.startConnecting()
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
        // Before anything else can fail and schedule one: a retry that fires
        // after this would open a socket nobody asked for.
        retryTask?.cancel()
        retryTask = nil
        retrySchedule.reset()
        connectTask?.cancel()
        connectTask = nil
        stateTask?.cancel()
        stateTask = nil
        linkTask?.cancel()
        linkTask = nil
        commandChain?.cancel()
        commandChain = nil
        cancelPacing()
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
            // The stream opens with where the link is *now*, which for a
            // connect just starting is how the previous one ended — often
            // `.failed`, which would flip this attempt to an error and
            // schedule a retry on top of it. Only changes from here on count.
            var isReplay = true
            for await link in await self.connection.links() {
                guard !Task.isCancelled else { return }
                if isReplay {
                    isReplay = false
                    continue
                }
                switch link {
                case .disconnected:
                    // `connect()` closes before opening, so a transient
                    // disconnected here would flicker the UI for no reason.
                    if self.status != .connecting { self.status = .disconnected }
                case .connecting:
                    self.status = .connecting
                case .connected:
                    self.status = .connected
                    self.retrySchedule.reset()
                    self.clearError()
                case .reconnecting(let attempt, let total):
                    self.status = .reconnecting
                    self.log("Connection dropped; retrying (\(attempt)/\(total))…")
                case .failed(let reason):
                    self.status = .error
                    self.showError(reason)
                    self.log("Gave up reconnecting: \(reason)", level: .error)
                    // The actor has stopped trying; from here the slower
                    // schedule takes over, so a light that went away for a
                    // minute is not lost for the session.
                    self.scheduleRetry()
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
        let wasBackgroundOn = state.backgroundIsOn
        // A value kept for a light that is off stays what the panel shows
        // until it has been sent, not until the next notification — on a
        // `lamp15` every ambilight change re-reports the main light's old
        // brightness too.
        let holding = Set(held.keys).union(gated.map(\.field))
        state = state.merging(snapshot, ignoringSliders: isUserEditing, holding: holding)
        publishToWidget()

        // Switched on at the lamp: what was kept goes out now. Switched on by
        // something of ours that set its own values — a preset, a flow, the
        // sleep timer — the kept ones are stale and are dropped instead.
        if state.isOn { wasOn ? gated.removeAll { !$0.field.isBackground } : sendGated(main: true) }
        if state.backgroundIsOn {
            wasBackgroundOn ? gated.removeAll { $0.field.isBackground } : sendGated(main: false)
        }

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
        // Queued behind the power, so they reach a light that is on.
        if on { sendGated(main: true) }
        if on, !wasOn { onSwitchedOn?() }
    }

    /// - Parameter pacing: how the value reaches the light; see ``Pacing``.
    func setBrightness(_ value: Int, pacing: Pacing = .final) {
        if state.brightness != value { state.brightness = value }
        hold(.brightness)
        publishToWidget()
        pace(.brightness, value, pacing: pacing, canSend: { $0.state.isOn }) {
            try await $0.setBrightness($1, duration: $2)
        }
    }

    func setColorTemperature(_ kelvin: Int, pacing: Pacing = .final) {
        if state.colorTemperature != kelvin {
            state.colorTemperature = kelvin
            onColorSetByHand?()
        }
        hold(.colorTemperature)
        pace(.colorTemperature, kelvin, pacing: pacing, canSend: { $0.state.isOn }) {
            try await $0.setColorTemperature($1, duration: $2)
        }
    }

    /// Sets the main light's colour, on devices whose main channel has one.
    func setColor(rgb: Int) {
        state.rgb = rgb
        hold(.rgb)
        onColorSetByHand?()
        sendUnlessOff(.rgb, rgb) { try await $0.setColor(rgb: rgb) }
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
            sendUnlessOff(.rgb, rgb) { try await $0.setColor(rgb: rgb) }
            return
        }
        let (h, s) = Self.degrees(hue: hue, saturation: saturation)
        sendUnlessOff(.rgb, rgb) { try await $0.setColor(hue: h, saturation: s) }
    }

    func setBackgroundColor(hue: Double, saturation: Double) {
        let rgb = ColorConversion.rgb(hue: hue, saturation: saturation)
        state.backgroundRGB = rgb
        hold(.backgroundRGB)
        onColorSetByHand?()

        guard device.supports(.backgroundSetHSV) else {
            sendUnlessOff(.backgroundRGB, rgb) { try await $0.setBackgroundColor(rgb: rgb) }
            return
        }
        let (h, s) = Self.degrees(hue: hue, saturation: saturation)
        sendUnlessOff(.backgroundRGB, rgb) { try await $0.setBackgroundColor(hue: h, saturation: s) }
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
        if on { sendGated(main: false) }
    }

    func setBackgroundBrightness(_ value: Int, pacing: Pacing = .final) {
        if state.backgroundBrightness != value { state.backgroundBrightness = value }
        hold(.backgroundBrightness)
        pace(.backgroundBrightness, value, pacing: pacing, canSend: { $0.state.backgroundIsOn }) {
            try await $0.setBackgroundBrightness($1, duration: $2)
        }
    }

    func setBackgroundColor(rgb: Int) {
        state.backgroundRGB = rgb
        hold(.backgroundRGB)
        onColorSetByHand?()
        sendUnlessOff(.backgroundRGB, rgb) { try await $0.setBackgroundColor(rgb: rgb) }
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

    /// How a value from a control reaches the light.
    enum Pacing {
        /// A value that has to land — a release, a button, a preset. Always
        /// sent at once, unless the light is off and would refuse it.
        case final
        /// One tick of a drag: sent only when the pacer and the shared budget
        /// allow, latest wins in between.
        case drag
        /// A key press or VoiceOver adjustment on a slider: paced like a drag,
        /// and released on its own once the keys have been still for
        /// ``LightController/stepSettleTime``, since there is no hand to let go.
        case step
    }

    /// Sends a slider's value through its field's ``CommandPacer``.
    ///
    /// A live value goes out only when the pacer and the shared
    /// ``CommandBudget`` allow it, faded over the gap since the previous one
    /// so the steps blend; otherwise one trailing task waits for the next
    /// opening and sends whatever is newest by then. A final value goes out at
    /// once, at the default fade, and ends the gesture.
    ///
    /// Nothing is sent for a light that is off: the device rejects brightness
    /// and temperature then, and each rejection is an error banner and a
    /// command spent. The value stays in `state` and goes out once the light is
    /// switched on here; see ``sendGated(main:)``.
    ///
    /// While screen matching streams over this same connection — 30 commands
    /// a minute paced, 50 for sections — no live value goes out at all, and a
    /// final one waits (latest wins) until the minute has room for it under
    /// ``streamingConnectionCap``, the stream's own sends counted.
    ///
    /// - Parameter reentry: a trailing send coming back for its opening, which
    ///   must not restart or cancel a key-driven settle.
    private func pace(_ field: LightField, _ value: Int, pacing: Pacing, reentry: Bool = false,
                      canSend: @escaping (LightController) -> Bool,
                      send: @escaping @Sendable (YeelightConnection, Int, Int) async throws -> Void) {
        let now = ContinuousClock.now
        var pacer = pacers[field] ?? CommandPacer()
        defer { pacers[field] = pacer }

        if !reentry {
            switch pacing {
            case .step:
                // Restarted by every key press, so the release follows the last one.
                settleSends[field]?.cancel()
                settleSends[field] = Task { [weak self] in
                    try? await Task.sleep(for: Self.stepSettleTime)
                    guard !Task.isCancelled, let self else { return }
                    self.settleSends[field] = nil
                    self.pace(field, value, pacing: .final, canSend: canSend, send: send)
                }
            case .drag:
                // A hand has taken over; its own release ends this.
                settleSends[field]?.cancel()
                settleSends[field] = nil
            case .final:
                break
            }
        }

        guard pacing != .final else {
            trailingSends[field]?.cancel()
            trailingSends[field] = nil
            settleSends[field]?.cancel()
            settleSends[field] = nil
            // Whatever live value is still queued is superseded by this one.
            queuedLive[field] = nil
            guard canSend(self) else {
                pacer.endGesture()
                keepGated(field, value) { try await send($0, value, YeelightConnection.defaultDuration) }
                return
            }
            if ambient.streamsOverControlConnection,
               let slot = liveBudget.nextSlot(within: Self.streamingConnectionCap, at: now), slot > now {
                pacer.hold(value)
                trailingSends[field] = Task { [weak self] in
                    try? await Task.sleep(until: slot, clock: .continuous)
                    guard !Task.isCancelled, let self else { return }
                    self.trailingSends[field] = nil
                    guard let latest = self.pacers[field]?.pending else { return }
                    self.pace(field, latest, pacing: .final, reentry: true, canSend: canSend, send: send)
                }
                return
            }
            dropGated(field)
            guard let final = pacer.finish(with: value, at: now, budget: &liveBudget) else { return }
            perform { try await send($0, final, YeelightConnection.defaultDuration) }
            return
        }

        guard canSend(self), !ambient.streamsOverControlConnection else { return }
        let fade = pacer.transitionMs(at: now)
        if let next = pacer.offer(value, at: now, budget: &liveBudget) {
            enqueueLive(field, value: next, fade: fade, send: send)
        } else if trailingSends[field] == nil, let opening = pacer.nextSendTime(budget: liveBudget) {
            trailingSends[field] = Task { [weak self] in
                try? await Task.sleep(until: opening, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                self.trailingSends[field] = nil
                // Whatever is newest now, not what was pending when this was
                // scheduled. Re-entering also reschedules if still too early.
                guard let latest = self.pacers[field]?.pending else { return }
                self.pace(field, latest, pacing: pacing, reentry: true, canSend: canSend, send: send)
            }
        }
    }

    /// Queues a live value, at most one per field.
    ///
    /// Behind a light that has stalled, every queued command waits out its
    /// timeout, so forty paced values could hold the queue for minutes and
    /// replay a whole drag afterwards. Instead the queued command reads the
    /// field's newest value when it actually runs, a newer one replaces it
    /// rather than queueing behind it, and a final value clears it.
    private func enqueueLive(_ field: LightField, value: Int, fade: Int,
                             send: @escaping @Sendable (YeelightConnection, Int, Int) async throws -> Void) {
        let alreadyQueued = queuedLive[field] != nil
        queuedLive[field] = (value, fade)
        guard !alreadyQueued else { return }
        perform { [weak self] connection in
            guard let latest = await self?.takeQueuedLive(field) else { return }
            try await send(connection, latest.value, latest.fade)
        }
    }

    private func takeQueuedLive(_ field: LightField) -> (value: Int, fade: Int)? {
        queuedLive.removeValue(forKey: field)
    }

    /// Sends a colour unless its light is off, in which case it is kept for
    /// when the light comes on. The device refuses colour while off.
    private func sendUnlessOff(_ field: LightField, _ value: Int,
                               command: @escaping @Sendable (YeelightConnection) async throws -> Void) {
        let isOn = field.isBackground ? state.backgroundIsOn : state.isOn
        guard isOn else {
            keepGated(field, value, command: command)
            return
        }
        dropGated(field)
        perform(command)
    }

    private func keepGated(_ field: LightField, _ value: Int,
                           command: @escaping @Sendable (YeelightConnection) async throws -> Void) {
        dropGated(field)
        gated.append((field, value, command))
    }

    private func dropGated(_ field: LightField) {
        gated.removeAll { $0.field == field }
    }

    /// Sends, once, what was kept while one light was off — queued after the
    /// power command, in the order it was set, so a temperature chosen after a
    /// colour still wins. Only a value the panel still shows: one the device
    /// has since replaced is not the user's choice any more.
    private func sendGated(main: Bool) {
        let due = gated.filter { $0.field.isBackground != main }
        gated.removeAll { $0.field.isBackground != main }
        for entry in due where state.value(of: entry.field) == entry.value {
            perform(entry.command)
        }
    }

    /// Drops every waiting slider send and forgets the budget, which belonged
    /// to a connection that is being closed.
    private func cancelPacing() {
        trailingSends.values.forEach { $0.cancel() }
        trailingSends = [:]
        settleSends.values.forEach { $0.cancel() }
        settleSends = [:]
        queuedLive = [:]
        pacers = [:]
        liveBudget = CommandBudget(minGap: Self.liveGap)
    }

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
                // A command that went through is the plainest proof the
                // trouble behind the last message is over.
                self?.clearError()
            } catch {
                self?.report(error)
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
    ///
    /// Also stops everything that would open it again: a pending retry, and a
    /// connect in flight — which the close makes fail, and which would
    /// otherwise schedule a retry of its own while the machine sleeps. Waking
    /// reconnects explicitly.
    func releaseConnection(timeout: TimeInterval) {
        retryTask?.cancel()
        retryTask = nil
        retrySchedule.reset()
        connectTask?.cancel()
        connectTask = nil
        cancelPacing()
        status = .disconnected
        let connection = self.connection
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            await connection.close()
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + timeout)
    }

    private func report(_ error: Error) {
        showError(error.localizedDescription)
        log("Command failed: \(error.localizedDescription)", level: .error)
    }

    /// Puts a message up, and takes it down again after a while.
    ///
    /// It used to come down only when the link reported `.connected` again, so
    /// a single timed-out command left the banner up for the rest of the
    /// session over a light that was working fine. A newer message restarts
    /// the clock rather than inheriting what was left of the old one.
    private func showError(_ message: String) {
        lastError = message
        errorClearTask?.cancel()
        errorClearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.errorDisplayTime)
            guard !Task.isCancelled, let self else { return }
            self.errorClearTask = nil
            // On the error screen the message *is* the explanation of why the
            // panel is empty, not a banner over working controls, so it stays
            // until the light is reached.
            guard self.status == .connected else { return }
            self.lastError = nil
        }
    }

    private func clearError() {
        errorClearTask?.cancel()
        errorClearTask = nil
        // Checked first: assigning even an unchanged value to a `@Published`
        // property re-renders every view watching this controller, and this
        // runs after every command.
        if lastError != nil { lastError = nil }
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

    /// Whether the ambilight carries it rather than the main light.
    var isBackground: Bool {
        switch self {
        case .backgroundIsOn, .backgroundBrightness, .backgroundRGB: return true
        default: return false
        }
    }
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
    /// Whether the main light is showing `rgb` rather than `colorTemperature`,
    /// as the device last reported it (`color_mode`). Needed to tell a bulb set
    /// to a colour from the same bulb set to a white, which both values exist
    /// for at once.
    var mainShowsColor = false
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

    /// The integer a paced or kept field holds; `nil` for the switches.
    func value(of field: LightField) -> Int? {
        switch field {
        case .brightness: return brightness
        case .colorTemperature: return colorTemperature
        case .rgb: return rgb
        case .backgroundBrightness: return backgroundBrightness
        case .backgroundRGB: return backgroundRGB
        case .isOn, .backgroundIsOn: return nil
        }
    }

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
        if let mode = snapshot.colorMode { result.mainShowsColor = mode != .colorTemperature }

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
