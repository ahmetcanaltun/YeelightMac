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

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.connection.connect()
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

    func disconnect() {
        // Before closing: music mode holds a second socket and leaves the device
        // not reporting state, and both outlive the connection if not stopped.
        ambient.stop()
        stateTask?.cancel()
        stateTask = nil
        status = .disconnected
        Task { [connection] in await connection.close() }
    }

    func refreshState() {
        Task { [weak self] in
            guard let self else { return }
            do { try await self.connection.refreshState() } catch { self.report(error) }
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

    // MARK: - Effects

    /// Effects are handed to the device as a colour flow rather than stepped
    /// from here: one command instead of one per frame, so the 60-per-minute
    /// quota stops mattering and the flow survives the app quitting.
    func startEffect(_ flow: ColorFlow) {
        // Optimistic so the indicator responds at once; the device's own
        // `flowing` property corrects it on the next notification.
        state.isFlowing = true
        perform { try await $0.startOnAvailableEndpoint(flow) }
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
