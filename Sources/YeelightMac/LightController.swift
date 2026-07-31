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

    let device: YeelightDevice

    @Published private(set) var status: ConnectionStatus = .disconnected
    /// True once the first state has been read, so the UI can avoid showing
    /// defaults as though they were the device's real state.
    @Published private(set) var stateLoaded = false
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []

    @Published private(set) var state = LightState()

    /// A colour flow is running on the device.
    ///
    /// Read from the device rather than tracked locally: a flow outlives the
    /// connection that started it, so after a relaunch our own guess would be
    /// wrong while the light is still cycling.
    var isRunningEffect: Bool { state.isFlowing }

    private let connection: YeelightConnection
    private var stateTask: Task<Void, Never>?
    /// Held so tearing the controller down cannot leave a connect in flight that
    /// later reports success on a device the user has already switched away from.
    private var connectTask: Task<Void, Never>?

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
        self.ambient = AmbientSync(device: device, connection: connection)
    }

    deinit {
        stateTask?.cancel()
        let connection = self.connection
        Task { await connection.close() }
    }

    var supportsColorEffects: Bool { device.colorMethod != nil }
    var hasBackgroundLight: Bool { device.support.isEmpty || device.hasBackgroundLight }

    // MARK: - Lifecycle

    func connect() {
        guard status != .connected, status != .connecting else { return }
        status = .connecting
        stateLoaded = false
        log("Connecting to \(device.host):\(device.port)…")

        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.connection.connect()
                guard !Task.isCancelled else { return }
                self.status = .connected
                self.log("Connected.")
                self.observeState()
                try await self.connection.refreshState()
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

    private func apply(_ snapshot: YeelightState) {
        state = state.merging(snapshot, ignoringSliders: isUserEditing)
        publishToWidget()
    }

    // MARK: - Commands

    func setPower(_ on: Bool) {
        state.isOn = on // optimistic, so the toggle does not lag the network
        publishToWidget()
        perform { try await $0.setPower(on) }
    }

    func setBrightness(_ value: Int) {
        state.brightness = value
        publishToWidget()
        perform { try await $0.setBrightness(value) }
    }

    func setColorTemperature(_ kelvin: Int) {
        state.colorTemperature = kelvin
        perform { try await $0.setColorTemperature(kelvin) }
    }

    func setBackgroundPower(_ on: Bool) {
        state.backgroundIsOn = on
        perform { try await $0.setBackgroundPower(on) }
    }

    func setBackgroundBrightness(_ value: Int) {
        state.backgroundBrightness = value
        perform { try await $0.setBackgroundBrightness(value) }
    }

    func setBackgroundColor(rgb: Int) {
        state.backgroundRGB = rgb
        perform { try await $0.setBackgroundColor(rgb: rgb) }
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
        publishToWidget()

        let device = self.device
        perform { connection in
            try await Self.apply(preset.main, to: .main, on: connection, device: device)

            guard device.hasBackgroundLight else { return }
            switch preset.background {
            case .off:
                try await connection.setBackgroundPower(false)
            case .scene(let scene):
                try await Self.apply(scene, to: .background, on: connection, device: device)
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
        // Optimistic so the indicator responds at once; the device's own
        // `flowing` property corrects it on the next notification.
        state.isFlowing = true

        let endpointIsBackground = device.colorMethod == .backgroundSetRGB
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
        state.isFlowing = false
        perform { try await $0.stopFlowOnAvailableEndpoint() }
    }

    // MARK: - Helpers

    private func perform(_ command: @escaping @Sendable (YeelightConnection) async throws -> Void) {
        Task { [weak self, connection] in
            do {
                try await command(connection)
            } catch {
                await self?.report(error)
            }
        }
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

    private func publishToWidget() {
        WidgetBridge.write(isOn: state.isOn,
                           brightness: state.brightness,
                           deviceName: device.displayName,
                           isConnected: status == .connected)
        WidgetCenter.shared.reloadAllTimelines()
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
    var backgroundIsOn = false
    var backgroundBrightness = 50
    var backgroundRGB: Int?
    var isFlowing = false

    /// Takes whatever the device reported, but leaves the values a slider owns
    /// alone while the user is dragging.
    func merging(_ snapshot: YeelightState, ignoringSliders: Bool) -> LightState {
        var result = self
        if let value = snapshot.isOn { result.isOn = value }
        if let value = snapshot.backgroundIsOn { result.backgroundIsOn = value }
        if let value = snapshot.backgroundRGB { result.backgroundRGB = value }
        // Whichever endpoint this device animates on is the one that matters.
        if let value = snapshot.backgroundIsFlowing ?? snapshot.isFlowing {
            result.isFlowing = value
        }

        guard !ignoringSliders else { return result }
        if let value = snapshot.brightness { result.brightness = value }
        if let value = snapshot.colorTemperature { result.colorTemperature = value }
        if let value = snapshot.backgroundBrightness { result.backgroundBrightness = value }
        return result
    }
}
