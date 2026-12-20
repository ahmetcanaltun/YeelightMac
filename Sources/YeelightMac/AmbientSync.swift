//
//  AmbientSync.swift
//  YeelightMac
//

import Foundation
import Combine
import YeelightKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "AmbientSync")

/// Drives one light live, from the screen or from an animation of our own.
///
/// Both sources want exactly the same scarce thing — a quota-free channel, the
/// light powered on, and the sections addressed in order — so they are one
/// object rather than two. That also makes them mutually exclusive by
/// construction, and two things writing colours to one light at once is a bug
/// this project has already paid for once.
///
/// How fast this can run is decided entirely by the device, and the two devices
/// this was built against sit on opposite sides of that line:
///
/// - **Music mode** (`set_music`): the app listens and the device dials back,
///   after which commands are free of the 60-per-minute quota. Colours are sent
///   `sudden` many times a second.
/// - **Everything else**, including the Monitor Light Bar: one colour every two
///   seconds, sent `smooth` with a two-second transition so the device
///   interpolates the gap itself. That is 30 commands a minute — half the quota
///   — and it looks continuous rather than stepped.
@MainActor
final class AmbientSync: ObservableObject {

    /// Where the colours come from. Which effect is a separate, live-editable
    /// setting rather than part of the source, so moving a slider changes the
    /// animation without dropping the channel and starting again.
    enum Source: Equatable {
        case screen
        /// An animation generated here, a colour per section per frame.
        case effect
    }

    enum Mode: Equatable {
        /// The light's sections are driven independently, so the left of the
        /// screen reaches the left of the light. `fast` is false when the
        /// updates have to go over the quota-limited connection.
        case segmented(zones: Int, fast: Bool)
        /// One colour, on a quota-free channel, at the sampling rate.
        case streaming
        /// One colour, quota-limited; the device tweens between what we send.
        case paced
        /// An effect of ours is running, over `zones` sections.
        case effect(zones: Int)
    }

    @Published private(set) var isRunning = false
    @Published private(set) var mode: Mode?
    @Published private(set) var lastError: String?

    /// The last attempt to match the screen was refused for want of Screen
    /// Recording permission.
    ///
    /// Kept apart from ``lastError`` because it is the one failure the user can
    /// do something about, and a sentence in grey text is not an offer of help.
    /// macOS provides no way to ask whether the permission is granted — only to
    /// try — so this is what trying told us.
    @Published private(set) var needsScreenRecording = false

    /// The colours last sent to the light's sections, so the panel can draw what
    /// is actually on the wall. One entry means the whole light was set to one
    /// colour.
    ///
    /// Throttled rather than published per frame: the streaming paths send
    /// sixteen times a second and this drives a four-pixel line, so republishing
    /// every frame would rebuild the panel at the sampler's rate for a change
    /// nobody can see.
    ///
    /// Outlives the run that produced it. Stopping an effect leaves its last
    /// frame on the light, so clearing this would replace something true with
    /// nothing.
    ///
    /// Published from ``frame``, not from here: everything that observes this
    /// object would otherwise be rebuilt five times a second while a stream
    /// runs, for a change only the light line draws.
    var previewColors: [Int] { frame.colors }

    /// The preview frames, as their own observable so only the view that
    /// draws them subscribes to them.
    let frame = PreviewFrame()
    /// What is being asked for, which is known before the channel is open and
    /// therefore before ``mode``. The UI shows which effect is selected from it.
    @Published private(set) var source: Source = .screen

    /// The effect and its settings, whether or not one is playing.
    ///
    /// Read by the running loop every frame, so speed, intensity and palette
    /// can be moved while the light is animating — a slider that only took
    /// effect on the next start would be untunable, since the thing being tuned
    /// is what it looks like *now*.
    ///
    /// Survives quitting: nobody wants to find their settings again every
    /// launch, and these are settings rather than state.
    @Published var effect: SegmentEffect = EffectSettingsStore.load() {
        didSet { EffectSettingsStore.save(effect) }
    }

    /// Sampling cadence for each mode, and the transition the device is asked
    /// to make between two samples.
    private static let musicInterval = Duration.milliseconds(60)
    private static let pacedInterval = Duration.seconds(2)

    /// Cadence for segment updates while they still travel over the ordinary
    /// connection.
    ///
    /// Segments are not a quota-free channel — that is music mode, and the
    /// devices with segments are exactly the ones without it. At 60 commands a
    /// minute this leaves headroom for the state reads that share the
    /// connection. Sending at the music-mode rate here is 16 times the quota and
    /// the device starts rejecting within seconds.
    private static let segmentInterval = Duration.milliseconds(1200)

    /// How much of the screen, from the top, feeds the light. These lights clamp
    /// to the top of a monitor and wash the wall behind its upper edge, so the
    /// dock and the bottom of a wallpaper are not what they should be showing.
    private static let sampledTopFraction = 0.5

    /// Set again when a hand-entered device is measured after connecting; which
    /// channel and which endpoint this can use both come from it.
    var device: YeelightDevice
    private let connection: YeelightConnection
    private let sampler = ScreenSampler()
    private var task: Task<Void, Never>?
    /// Which run is the current one; see ``start(_:)``.
    private var generation = 0
    private var session: YeelightMusicSession?
    private var udpSession: YeelightUDPSession?

    private var cancellables: Set<AnyCancellable> = []

    /// Told about every frame sent over the quota-limited control connection,
    /// so the owner can count it against the same minute as its own commands.
    var onControlSend: (() -> Void)?

    init(device: YeelightDevice, connection: YeelightConnection) {
        self.device = device
        self.connection = connection

        // Followed for the object's whole life rather than read at start, so
        // moving a slider in Settings reaches a run already in progress.
        // `CombineLatest` fires once straight away, which seeds the sampler.
        let settings = AppSettings.shared
        settings.$screenMatchSaturation
            .combineLatest(settings.$screenMatchGamma)
            .sink { [sampler] saturation, gamma in
                sampler.setTaste(saturationBoost: saturation, gamma: gamma)
            }
            .store(in: &cancellables)
    }

    deinit {
        task?.cancel()
    }

    /// Whether this device can have its colour driven at all.
    var isSupported: Bool { device.colorMethod != nil }

    /// Whether an effect of ours can run on this device.
    ///
    /// It needs a quota-free channel. Sixteen frames a second against sixty
    /// commands a minute is not a slower effect, it is a rejected one — so
    /// where there is no such channel the device's own colour flows are the
    /// honest offer, and they run without the app anyway.
    var canRunEffects: Bool {
        isSupported && (YeelightUDPSession.isSupported(device) || device.supports(.setMusic))
    }

    func start() { start(.screen) }

    /// Starts, or switches what is driving the light.
    ///
    /// Switching sources tears the channel down and opens it again, which is a
    /// few milliseconds and keeps the setup in one place. Asking for what is
    /// already running does nothing rather than restarting it.
    func start(_ source: Source) {
        guard isSupported else { return }
        if isRunning {
            guard source != self.source else { return }
            stop()
        }
        self.source = source
        isRunning = true
        lastError = nil
        needsScreenRecording = false

        // A cancelled run finishes asynchronously, after this method has already
        // started its replacement. Without something to tell the two apart, the
        // old one's tidying up would tear down the new one — switching from one
        // effect to another would stop the light instead of changing it.
        generation += 1
        let generation = self.generation
        task = Task { [weak self] in await self?.run(generation: generation) }
    }

    func stop() {
        task?.cancel()
        task = nil
        sampler.stop()
        isRunning = false
        mode = nil
        // `previewColors` is deliberately *not* cleared: stopping does not undo
        // the last frame, so those colours are still what the light is showing.
        // Only the throttle is reset, so the next run publishes at once.
        lastPreview = nil

        if let session {
            self.session = nil
            Task { await session.stopAndNotifyDevice() }
        }
        if let udpSession {
            self.udpSession = nil
            Task { await udpSession.stop() }
        }
    }

    /// Whether the *screen* is what is driving the light. The switch in the UI
    /// must not read as on because an effect happens to be running.
    var isMatchingScreen: Bool { isRunning && source == .screen }

    /// Whether an effect of ours is playing, as opposed to nothing or the
    /// screen.
    var isPlayingEffect: Bool { isRunning && source == .effect }

    /// Whether what is running sends over the quota-limited control
    /// connection — the paced single colour, or sections without a UDP
    /// session. Sliders must not add live values on top of that; see
    /// ``LightController/Pacing``.
    var streamsOverControlConnection: Bool {
        guard isRunning else { return false }
        switch mode {
        case .paced: return true
        case .segmented(_, let fast): return !fast
        default: return false
        }
    }

    /// Changes the settings. A playing effect picks them up on its next frame,
    /// a stopped one keeps them for next time.
    func retune(_ effect: SegmentEffect) {
        self.effect = effect
    }

    func play(_ effect: SegmentEffect) {
        self.effect = effect
        if !isPlayingEffect { start(.effect) }
    }

    func toggle() { isMatchingScreen ? stop() : start(.screen) }

    // MARK: - Internals

    private func run(generation: Int) async {
        /// True while this is still the run the object is showing. A superseded
        /// run must not touch published state on its way out.
        var isCurrent: Bool { generation == self.generation }

        do {
            // `set_rgb` and friends are only accepted while the light is on, so
            // a sync that starts against a dark light would silently do nothing.
            try await powerOnColorEndpoint()
            guard isCurrent else { return }

            // Segments win over one colour: matching *where* the colour is on
            // screen is a bigger difference than matching it sooner.
            let zones = ProductFacts.segmentCount(of: device)

            // Two quota-free channels exist and no device has both. The lights
            // with segments are precisely the ones without music mode, which is
            // why the UDP session matters here — without it, segment updates
            // crawl along at the 60-per-minute limit.
            //
            // Opening a channel is not cancellable, so a superseded run can
            // arrive here holding a live session. It has to close its own rather
            // than store it: overwriting `udpSession` would drop the session the
            // current run is using without ever stopping it, and the device
            // holds what it is not told to release.
            let udp = await startUDPSessionIfSupported()
            guard isCurrent else {
                await udp?.stop()
                return
            }
            self.udpSession = udp

            let session = udp == nil ? try await startMusicSessionIfSupported() : nil
            guard isCurrent else {
                await session?.stopAndNotifyDevice()
                return
            }
            self.session = session

            let quotaFree = udp != nil || session != nil

            switch source {
            case .screen:
                try await matchScreen(zones: zones, udp: udp, session: session, quotaFree: quotaFree)
            case .effect:
                try await runEffect(zones: zones, udp: udp, session: session, quotaFree: quotaFree)
            }
        } catch {
            if !(error is CancellationError), isCurrent { fail(with: error) }
        }

        if isRunning, isCurrent { stop() }
    }

    private func matchScreen(zones: Int?,
                             udp: YeelightUDPSession?,
                             session: YeelightMusicSession?,
                             quotaFree: Bool) async throws {
        if let zones {
            mode = .segmented(zones: zones, fast: udp != nil)
        } else {
            mode = quotaFree ? .streaming : .paced
        }

        let interval: Duration
        if zones != nil {
            interval = udp == nil ? Self.segmentInterval : Self.musicInterval
        } else {
            interval = quotaFree ? Self.musicInterval : Self.pacedInterval
        }
        let colors = try await sampler.start(interval: interval,
                                             zones: zones ?? 0,
                                             topFraction: Self.sampledTopFraction)

        for await color in colors {
            guard !Task.isCancelled else { break }
            preview(zones != nil && !color.zones.isEmpty ? color.zones : [color.rgb])
            if zones != nil, !color.zones.isEmpty {
                try await send(color.zones, udp: udp, session: session)
            } else if let udp {
                try await udp.setColor(rgb: color.rgb)
            } else if let session {
                try await session.setColor(rgb: color.rgb)
            } else {
                onControlSend?()
                try await connection.setColorOnAvailableEndpoint(
                    rgb: color.rgb,
                    effect: .smooth,
                    duration: Int(Self.pacedInterval.milliseconds))
            }
        }
    }

    /// Drives an effect of ours, frame by frame.
    ///
    /// Unlike screen matching there is no slow fallback: an effect is motion,
    /// and motion at one frame a second is not a dimmer version of the same
    /// thing. Devices without a fast channel are offered the device-side colour
    /// flows instead, which do not have this problem because they run there.
    ///
    /// The frame is a function of elapsed time rather than of how many frames
    /// have been sent, so a late frame corrects itself instead of the animation
    /// falling behind.
    private func runEffect(zones: Int?,
                           udp: YeelightUDPSession?,
                           session: YeelightMusicSession?,
                           quotaFree: Bool) async throws {
        guard quotaFree else { throw EffectError.needsFastChannel }

        let sections = zones ?? 1
        mode = .effect(zones: sections)

        let started = ContinuousClock.now
        while !Task.isCancelled {
            let elapsed = (ContinuousClock.now - started).seconds
            // Read rather than captured, so retuning reaches the next frame.
            let colors = effect.colors(zones: sections, at: elapsed)
            preview(colors)

            if zones != nil {
                try await send(colors, udp: udp, session: session)
            } else if let udp {
                try await udp.setColor(rgb: colors[0])
            } else if let session {
                try await session.setColor(rgb: colors[0])
            }
            try await Task.sleep(for: Self.musicInterval)
        }
    }

    /// How often the preview line is allowed to change. Five times a second is
    /// past the point where a strip of pixels reads as smooth.
    private static let previewInterval = Duration.milliseconds(200)
    private var lastPreview: ContinuousClock.Instant?

    /// Records a frame for the panel, at most once per ``previewInterval``.
    private func preview(_ colors: [Int]) {
        let now = ContinuousClock.now
        if let lastPreview, now - lastPreview < Self.previewInterval { return }
        lastPreview = now
        frame.colors = colors
    }

    /// One frame of section colours, over whichever channel is open.
    private func send(_ colors: [Int],
                      udp: YeelightUDPSession?,
                      session: YeelightMusicSession?) async throws {
        if let udp {
            try await udp.setSegmentColors(colors)
        } else {
            // No device seen so far has both segments and music mode — they are
            // opposite sides of the same split — so in practice this is the
            // quota-limited connection, paced accordingly by the caller.
            onControlSend?()
            try await connection.setSegmentColors(colors)
        }
    }

    /// Opens the UDP channel, or returns nil when this device has none.
    ///
    /// Failing to open it is never fatal: everything still works over the
    /// ordinary connection, only slower. The channel is undocumented, so
    /// treating a refusal as an error would be a poor trade.
    private func startUDPSessionIfSupported() async -> YeelightUDPSession? {
        guard let session = YeelightUDPSession(device: device) else { return nil }
        do {
            try await session.start()
            logger.debug("UDP session active; streaming without a command quota")
            return session
        } catch {
            logger.warning("UDP session unavailable (\(error.localizedDescription, privacy: .public)); falling back")
            return nil
        }
    }

    /// Returns a live music session, or `nil` when this device has none and the
    /// paced path should be used instead.
    ///
    /// A device that advertises music mode but never dials back is not fatal —
    /// falling back is better than refusing to sync at all.
    private func startMusicSessionIfSupported() async throws -> YeelightMusicSession? {
        guard device.supports(.setMusic) else { return nil }

        let session = YeelightMusicSession(device: device, control: connection)
        do {
            try await session.start()
            logger.debug("Music mode active; sampling without a command quota")
            return session
        } catch {
            logger.warning("Music mode unavailable (\(error.localizedDescription, privacy: .public)); falling back to paced updates")
            return nil
        }
    }

    private func powerOnColorEndpoint() async throws {
        if device.colorMethod == .backgroundSetRGB {
            try await connection.setBackgroundPower(true)
        } else {
            try await connection.setPower(true)
        }
    }

    private func fail(with error: Error) {
        if case ScreenSamplerError.permissionDenied = error { needsScreenRecording = true }
        lastError = error.localizedDescription
        logger.error("Ambient sync stopped: \(error.localizedDescription, privacy: .public)")
    }
}

/// Remembers how the user last had each effect set up.
///
/// Per *pattern*, not one global setting. A comet tuned to a crawl and a plasma
/// tuned to a crawl are different numbers, and picking a pattern used to hand
/// back its factory defaults — so anyone who tuned one lost the tuning the next
/// time they tapped it. Now the defaults apply once, on the first use of a
/// pattern, and after that it comes back the way it was left.
///
/// Deliberately not per device: these are a taste, not a property of a light,
/// and having to retune after switching devices would be a strange thing to
/// live with. Stored as plain values rather than encoded, so a pattern or
/// palette that disappears in a later version falls back to a default instead
/// of failing to decode the rest.
enum EffectSettingsStore {

    private static let patternKey = "effect.pattern"

    private static func paletteKey(_ pattern: SegmentEffect.Pattern) -> String {
        "effect.\(pattern.rawValue).palette"
    }
    private static func speedKey(_ pattern: SegmentEffect.Pattern) -> String {
        "effect.\(pattern.rawValue).speed"
    }
    private static func intensityKey(_ pattern: SegmentEffect.Pattern) -> String {
        "effect.\(pattern.rawValue).intensity"
    }

    /// The effect the user last had selected, as they left it.
    static func load() -> SegmentEffect {
        let pattern = UserDefaults.standard.string(forKey: patternKey)
            .flatMap(SegmentEffect.Pattern.init(rawValue:)) ?? .comet
        return settings(for: pattern)
    }

    /// One pattern as the user last left it, or its own defaults if they never
    /// touched it. `SegmentEffect`'s initialiser supplies the defaults for every
    /// value passed as `nil`, which is what makes an untouched pattern arrive
    /// looking the way it was designed to.
    static func settings(for pattern: SegmentEffect.Pattern) -> SegmentEffect {
        let defaults = UserDefaults.standard
        return SegmentEffect(
            pattern: pattern,
            palette: defaults.string(forKey: paletteKey(pattern)).flatMap(Palette.named),
            speed: defaults.object(forKey: speedKey(pattern)) as? Double,
            intensity: defaults.object(forKey: intensityKey(pattern)) as? Double
        )
    }

    static func save(_ effect: SegmentEffect) {
        let defaults = UserDefaults.standard
        defaults.set(effect.pattern.rawValue, forKey: patternKey)
        defaults.set(effect.palette.name, forKey: paletteKey(effect.pattern))
        defaults.set(effect.speed, forKey: speedKey(effect.pattern))
        defaults.set(effect.intensity, forKey: intensityKey(effect.pattern))
    }
}

/// Why an effect could not run. Rare enough to be one case, and the message is
/// shown to the user rather than logged.
enum EffectError: LocalizedError {
    case needsFastChannel

    var errorDescription: String? {
        switch self {
        case .needsFastChannel:
            return String(localized: "This light has no fast channel, so effects have to run on the device itself.")
        }
    }
}

private extension Duration {
    var milliseconds: Int64 {
        components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
    }

    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// The colours last sent to the light, at the throttled preview rate.
@MainActor
final class PreviewFrame: ObservableObject {
    @Published fileprivate(set) var colors: [Int] = []
}
