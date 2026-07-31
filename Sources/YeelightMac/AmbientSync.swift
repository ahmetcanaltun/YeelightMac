//
//  AmbientSync.swift
//  YeelightMac
//

import Foundation
import YeelightKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "AmbientSync")

/// Drives one light from the colour of the screen.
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

    enum Mode: Equatable {
        /// The light's sections are driven independently, so the left of the
        /// screen reaches the left of the light. `fast` is false when the
        /// updates have to go over the quota-limited connection.
        case segmented(zones: Int, fast: Bool)
        /// One colour, on a quota-free channel, at the sampling rate.
        case streaming
        /// One colour, quota-limited; the device tweens between what we send.
        case paced
    }

    @Published private(set) var isRunning = false
    @Published private(set) var mode: Mode?
    @Published private(set) var lastError: String?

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
    private var session: YeelightMusicSession?
    private var udpSession: YeelightUDPSession?

    init(device: YeelightDevice, connection: YeelightConnection) {
        self.device = device
        self.connection = connection
    }

    deinit {
        task?.cancel()
    }

    /// Whether this device can have its colour driven at all.
    var isSupported: Bool { device.colorMethod != nil }

    func start() {
        guard !isRunning, isSupported else { return }
        isRunning = true
        lastError = nil
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        task?.cancel()
        task = nil
        sampler.stop()
        isRunning = false
        mode = nil

        if let session {
            self.session = nil
            Task { await session.stopAndNotifyDevice() }
        }
        if let udpSession {
            self.udpSession = nil
            Task { await udpSession.stop() }
        }
    }

    func toggle() { isRunning ? stop() : start() }

    // MARK: - Internals

    private func run() async {
        do {
            // `set_rgb` and friends are only accepted while the light is on, so
            // a sync that starts against a dark light would silently do nothing.
            try await powerOnColorEndpoint()

            // Segments win over one colour: matching *where* the colour is on
            // screen is a bigger difference than matching it sooner.
            let zones = ProductFacts.segmentCount(of: device)

            // Two quota-free channels exist and no device has both. The lights
            // with segments are precisely the ones without music mode, which is
            // why the UDP session matters here — without it, segment updates
            // crawl along at the 60-per-minute limit.
            let udp = await startUDPSessionIfSupported()
            self.udpSession = udp
            let session = udp == nil ? try await startMusicSessionIfSupported() : nil
            self.session = session

            let quotaFree = udp != nil || session != nil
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
                if zones != nil, !color.zones.isEmpty {
                    if let udp {
                        try await udp.setSegmentColors(color.zones)
                    } else {
                        try await connection.setSegmentColors(color.zones)
                    }
                } else if let udp {
                    try await udp.setColor(rgb: color.rgb)
                } else if let session {
                    try await session.setColor(rgb: color.rgb)
                } else {
                    try await connection.setColorOnAvailableEndpoint(
                        rgb: color.rgb,
                        effect: .smooth,
                        duration: Int(Self.pacedInterval.milliseconds))
                }
            }
        } catch {
            if !(error is CancellationError) { fail(with: error) }
        }

        if isRunning { stop() }
    }

    /// Returns a live music session, or `nil` when this device has none and the
    /// paced path should be used instead.
    ///
    /// A device that advertises music mode but never dials back is not fatal —
    /// falling back is better than refusing to sync at all.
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
        lastError = error.localizedDescription
        logger.error("Ambient sync stopped: \(error.localizedDescription, privacy: .public)")
    }
}

private extension Duration {
    var milliseconds: Int64 {
        components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
    }
}
