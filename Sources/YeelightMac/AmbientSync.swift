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
        /// Quota-free, driven at the sampling rate.
        case musicMode
        /// Quota-limited; the device tweens between the colours we send.
        case paced
        /// The light's sections are driven independently, so the left of the
        /// screen reaches the left of the light.
        case segmented(zones: Int)
    }

    @Published private(set) var isRunning = false
    @Published private(set) var mode: Mode?
    @Published private(set) var lastError: String?

    /// Sampling cadence for each mode, and the transition the device is asked
    /// to make between two samples.
    private static let musicInterval = Duration.milliseconds(60)
    private static let pacedInterval = Duration.seconds(2)

    /// How much of the screen, from the top, feeds the light. These lights clamp
    /// to the top of a monitor and wash the wall behind its upper edge, so the
    /// dock and the bottom of a wallpaper are not what they should be showing.
    private static let sampledTopFraction = 0.5

    private let device: YeelightDevice
    private let connection: YeelightConnection
    private let sampler = ScreenSampler()
    private var task: Task<Void, Never>?
    private var session: YeelightMusicSession?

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
    }

    func toggle() { isRunning ? stop() : start() }

    // MARK: - Internals

    private func run() async {
        do {
            // `set_rgb` and friends are only accepted while the light is on, so
            // a sync that starts against a dark light would silently do nothing.
            try await powerOnColorEndpoint()

            // Segments win over music mode when both exist: matching *where* the
            // colour is on screen is a bigger difference than matching it sooner.
            let zones = await connection.segmentCount
            let session = zones == nil ? try await startMusicSessionIfSupported() : nil
            self.session = session

            if let zones {
                mode = .segmented(zones: zones)
            } else {
                mode = session == nil ? .paced : .musicMode
            }

            let interval = (session == nil && zones == nil) ? Self.pacedInterval : Self.musicInterval
            let colors = try await sampler.start(interval: interval,
                                                 zones: zones ?? 0,
                                                 topFraction: Self.sampledTopFraction)

            for await color in colors {
                guard !Task.isCancelled else { break }
                if zones != nil, !color.zones.isEmpty {
                    try await connection.setSegmentColors(color.zones)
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
