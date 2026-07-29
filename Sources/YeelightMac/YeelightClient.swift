//
//  YeelightClient.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import Foundation
import Network
import Combine
import WidgetKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "YeelightClient")

enum YeelightError: LocalizedError {
    case encodingFailed
    case timeout
    case connectionFailed(String)
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Failed to encode command"
        case .timeout:
            return "Command timed out"
        case .connectionFailed(let msg):
            return "Connection failed: \(msg)"
        case .commandFailed(let msg):
            return "Command failed: \(msg)"
        }
    }
}

/// Marked `@unchecked Sendable` deliberately: mutable state is confined either to
/// the serial `handlerQueue` (`responseHandlers`, `currentId`) or to the main
/// queue (every `@Published` property is only ever mutated inside a
/// `DispatchQueue.main.async` block), and continuation resumption is guarded by
/// its own `NSLock`. The compiler cannot see that discipline through the
/// `@Sendable` network callbacks, hence the explicit opt-out.
final class YeelightClient: ObservableObject, @unchecked Sendable {
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.yeelight.client")
    private let handlerQueue = DispatchQueue(label: "com.yeelight.handlers")

    @Published var status: ConnectionStatus = .disconnected
    @Published var state: YeelightState = YeelightState()
    @Published var stateLoaded: Bool = false  // True when initial state is fetched
    @Published var lastError: String? = nil
    @Published var logs: [String] = []

    private var responseHandlers: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var currentId: Int = 1

    let device: YeelightDevice
    private var isConnected = false
    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 5
    private var animationTask: Task<Void, Never>?
    
    init(device: YeelightDevice) {
        self.device = device
    }

    deinit {
        // Without this an in-flight effect keeps looping forever after the user
        // switches devices, because AppViewModel simply replaces the client.
        animationTask?.cancel()
        connection?.cancel()
    }
    
    func connect() {
        guard status != .connected && status != .connecting else { return }

        log("Connecting to \(device.ip):\(device.port)...")
        status = .connecting
        stateLoaded = false
        
        // Never leave a previous connection dangling — see attemptReconnect().
        connection?.cancel()
        connection = nil

        let nwParams = NWParameters.tcp

        // Timeout config
        let options = NWProtocolTCP.Options()
        options.connectionTimeout = 5 // seconds
        nwParams.defaultProtocolStack.transportProtocol = options

        connection = NWConnection(host: NWEndpoint.Host(device.ip),
                                  port: NWEndpoint.Port(integerLiteral: device.port), 
                                  using: nwParams)
        
        connection?.stateUpdateHandler = { [weak self] state in
            self?.handleConnectionState(state)
        }
        
        connection?.start(queue: queue)
        receiveNext()
    }
    
    func disconnect() {
        stopAnimation()
        connection?.cancel()
        connection = nil
        status = .disconnected
        log("Disconnected.")
    }
    
    private func handleConnectionState(_ state: NWConnection.State) {
        DispatchQueue.main.async {
            switch state {
            case .ready:
                self.status = .connected
                self.isConnected = true
                self.reconnectAttempts = 0
                self.log("Connection ready.")
                self.refreshState()
            case .failed(let error):
                self.status = .error
                self.lastError = error.localizedDescription
                self.log("Connection failed: \(error)")
                self.isConnected = false
                self.attemptReconnect()
            case .cancelled:
                self.status = .disconnected
                self.isConnected = false
            case .waiting(let error):
                self.status = .connecting
                self.log("Connection waiting: \(error)")
            default:
                break
            }
        }
    }

    private func attemptReconnect() {
        guard reconnectAttempts < maxReconnectAttempts else {
            log("Max reconnect attempts reached.")
            return
        }
        reconnectAttempts += 1
        let delay = Double(reconnectAttempts) * 2.0
        log("Reconnecting in \(delay)s (attempt \(reconnectAttempts)/\(maxReconnectAttempts))...")

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.status != .connected else { return }
            // Dropping the reference is not enough: an NWConnection stays alive
            // until it is cancelled, and the device only accepts 4 simultaneous
            // connections, so leaking one per retry wedges the light completely.
            self.connection?.cancel()
            self.connection = nil
            self.connect()
        }
    }
    
    private func receiveNext() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] (data, _, isComplete, error) in
            guard let self = self else { return }
            
            if let error = error {
                // Bailing out here without re-arming the receive loop leaves the
                // connection dead while the UI still shows "Connected", so the
                // failure has to be surfaced and a reconnect attempted.
                self.log("Receive error: \(error)", level: .error)
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.status = .error
                    self.lastError = error.localizedDescription
                    self.attemptReconnect()
                }
                return
            }

            if let data = data, !data.isEmpty {
                if let message = String(data: data, encoding: .utf8) {
                    // Split by newline in case multiple messages arrive together
                    let lines = message.split(separator: "\r\n")
                    for line in lines {
                         self.handleMessage(String(line))
                    }
                }
            }
            
            if isComplete {
                self.log("Connection closed by remote.")
                DispatchQueue.main.async { self.status = .disconnected }
            } else {
                self.receiveNext()
            }
        }
    }
    
    private func handleMessage(_ rawMessage: String) {
        guard let data = rawMessage.data(using: .utf8) else { return }

        do {
            if let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] {
                // Check if response - use handlerQueue for thread safety
                if let id = json["id"] as? Int {
                    handlerQueue.async { [weak self] in
                        if let handler = self?.responseHandlers.removeValue(forKey: id) {
                            if let result = json["result"] as? [Any] {
                                handler(.success(["result": result]))
                            } else if let error = json["error"] as? [String: Any] {
                                let msg = error["message"] as? String ?? "Unknown error"
                                handler(.failure(YeelightError.commandFailed(msg)))
                                DispatchQueue.main.async {
                                    self?.lastError = msg
                                }
                            } else {
                                handler(.success(json))
                            }
                        }
                    }
                }

                // Check if notification (prop change)
                if let method = json["method"] as? String, method == "props", let params = json["params"] as? [String: Any] {
                    self.updateState(from: params)
                }
            }
        } catch {
            log("JSON Parse Error: \(error)")
        }
    }
    
    // MARK: - Commands

    private func sendCommand(_ method: String, params: [Any]) async throws -> [String: Any] {
        let id = nextId()

        let cmd: [String: Any] = [
            "id": id,
            "method": method,
            "params": params
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: cmd, options: []),
              let jsonString = String(data: data, encoding: .utf8) else {
            throw YeelightError.encodingFailed
        }

        let payload = jsonString + "\r\n"
        guard let dataToSend = payload.data(using: .utf8) else {
            throw YeelightError.encodingFailed
        }

        return try await withCheckedThrowingContinuation { continuation in
            var hasResumed = false
            let resumeLock = NSLock()

            func safeResume(with result: Result<[String: Any], Error>) {
                resumeLock.lock()
                defer { resumeLock.unlock() }
                guard !hasResumed else { return }
                hasResumed = true

                // Remove handler to prevent duplicate calls
                self.handlerQueue.async {
                    self.responseHandlers.removeValue(forKey: id)
                }
                continuation.resume(with: result)
            }

            // Register handler BEFORE sending (thread-safe)
            handlerQueue.sync {
                self.responseHandlers[id] = { result in
                    safeResume(with: result)
                }
            }

            // Timeout mechanism
            DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
                safeResume(with: .failure(YeelightError.timeout))
            }

            connection?.send(content: dataToSend, completion: .contentProcessed({ [weak self] error in
                if let error = error {
                    self?.log("Send error: \(error)")
                    safeResume(with: .failure(error))
                } else {
                    self?.log("TX: \(jsonString)")
                }
            }))
        }
    }

    /// Command ids must be unique: two commands sharing an id would collide in
    /// `responseHandlers`. `sendCommand` runs from arbitrary Tasks, so the
    /// counter is confined to the same serial queue that owns the handler map.
    /// Internal rather than private so the uniqueness guarantee can be tested.
    func nextId() -> Int {
        handlerQueue.sync {
            currentId += 1
            return currentId
        }
    }

    private func log(_ msg: String, level: OSLogType = .debug) {
        logger.log(level: level, "\(msg, privacy: .public)")
        DispatchQueue.main.async {
            self.logs.append("[\(Date())] \(msg)")
            if self.logs.count > 100 { self.logs.removeFirst() }
        }
    }

    // MARK: - State Management
    
    func refreshState() {
        // Get all props
        Task {
            do {
                // "main_power" is asked for too: unsupported names simply come
                // back as "" and updateState ignores empty values.
                let props = ["power", "main_power", "bright", "ct", "rgb", "color_mode",
                             "bg_power", "bg_bright", "bg_rgb", "bg_ct", "bg_lmode"]
                let result = try await sendCommand("get_prop", params: props)
                if let values = result["result"] as? [Any] {
                    // Update state manually based on index
                    var newState = [String: Any]()
                    for (i, prop) in props.enumerated() {
                        if i < values.count {
                            newState[prop] = values[i]
                        }
                    }
                    self.updateState(from: newState)
                    DispatchQueue.main.async {
                        self.stateLoaded = true
                    }
                }
            } catch {
                log("Failed to refresh state: \(error)")
                DispatchQueue.main.async {
                    self.stateLoaded = true  // Mark as loaded even on error to show UI
                }
            }
        }
    }
    
    private func updateState(from params: [String: Any]) {
        DispatchQueue.main.async {
            var s = self.state
            
            // A property the device does not recognise comes back as an empty
            // string, which must not be mistaken for a real value.
            func string(_ key: String) -> String? {
                guard let value = params[key] as? String, !value.isEmpty else { return nil }
                return value
            }
            func int(_ key: String) -> Int? { string(key).flatMap(Int.init) }

            // Devices with a background light (e.g. the Monitor Light Bar, model
            // lamp15) answer get_prop with "power" but push notifications using
            // "main_power". Reading only "power" silently drops every main-light
            // change the device reports.
            if let p = string("main_power") ?? string("power") { s.power = (p == "on") }
            if let v = int("bright") { s.brightness = v }
            if let v = int("ct") { s.ct = v }
            if let v = int("rgb") { s.rgb = v }
            if let v = int("color_mode") { s.colorMode = v }

            // BG
            if let p = string("bg_power") { s.bgPower = (p == "on") }
            if let v = int("bg_bright") { s.bgBrightness = v }
            if let v = int("bg_ct") { s.bgCt = v }
            if let v = int("bg_rgb") { s.bgRgb = v }
            if let v = int("bg_lmode") { s.bgMode = v }

            self.state = s
            self.publishToWidget()
        }
    }

    /// Push the current state into the shared App Group so the widget can render
    /// it. The widget has no connection of its own, so this is its only source.
    private func publishToWidget() {
        WidgetBridge.write(isOn: state.power,
                           brightness: state.brightness,
                           deviceName: device.displayName,
                           isConnected: status == .connected)
        WidgetCenter.shared.reloadAllTimelines()
    }
    
    // MARK: - User Intent Actions

    private func executeCommand(_ method: String, params: [Any]) {
        Task {
            do {
                _ = try await sendCommand(method, params: params)
            } catch {
                log("Command '\(method)' failed: \(error.localizedDescription)", level: .error)
                await MainActor.run {
                    self.lastError = error.localizedDescription
                }
            }
        }
    }

    // Every direct control cancels a running effect first: otherwise Police or
    // Rainbow keeps writing colours and immediately overrides the user. The
    // effect loops call sendCommand directly, so they never cancel themselves.

    func setPower(_ on: Bool) {
        stopAnimation()
        state.power = on  // Update immediately for UI
        publishToWidget()
        executeCommand("set_power", params: [on ? "on" : "off", "smooth", 500])
    }

    func setBrightness(_ val: Int) {
        stopAnimation()
        state.brightness = val
        publishToWidget()
        executeCommand("set_bright", params: [val, "smooth", 500])
    }

    func setCt(_ val: Int) {
        stopAnimation()
        state.ct = val
        executeCommand("set_ct_abx", params: [val, "smooth", 500])
    }

    func setRgb(_ val: Int) {
        stopAnimation()
        state.rgb = val
        executeCommand("set_rgb", params: [val, "smooth", 500])
    }

    // Background
    func setBgPower(_ on: Bool) {
        stopAnimation()
        state.bgPower = on  // Update immediately for UI
        executeCommand("bg_set_power", params: [on ? "on" : "off", "smooth", 500])
    }

    func setBgBrightness(_ val: Int) {
        stopAnimation()
        state.bgBrightness = val
        executeCommand("bg_set_bright", params: [val, "smooth", 500])
    }

    func setBgCt(_ val: Int) {
        stopAnimation()
        state.bgCt = val
        executeCommand("bg_set_ct_abx", params: [val, "smooth", 500])
    }

    func setBgRgb(_ val: Int) {
        stopAnimation()
        state.bgRgb = val
        executeCommand("bg_set_rgb", params: [val, "smooth", 500])
    }

    // MARK: - Animation Effects

    /// The spec allows 60 commands per minute on a connection, so an effect may
    /// not step faster than once a second or the device starts rejecting.
    private static let effectInterval: UInt64 = 1_000_000_000

    /// Not every device can set a colour on the main light: the Monitor Light Bar
    /// (model `lamp15`) is colour-temperature only and puts RGB on its background
    /// light instead. Sending an unsupported method is rejected outright, so the
    /// effect has to target whatever this device actually advertises.
    private var colorMethod: String? {
        if device.support.isEmpty { return "set_rgb" } // unknown device, assume the common case
        if device.supports("set_rgb") { return "set_rgb" }
        if device.supports("bg_set_rgb") { return "bg_set_rgb" }
        return nil
    }

    /// Whether this device can run the Police/Rainbow effects at all.
    var supportsColorEffects: Bool { colorMethod != nil }

    func stopAnimation() {
        animationTask?.cancel()
        animationTask = nil
    }

    private func runColorLoop(name: String, colors: [Int], effect: String, duration: Int) {
        stopAnimation()

        guard let method = colorMethod else {
            log("\(name) unavailable: \(device.displayName) advertises no RGB method", level: .error)
            DispatchQueue.main.async {
                self.lastError = "This device does not support colour effects"
            }
            return
        }

        animationTask = Task { @MainActor in
            var index = 0
            while !Task.isCancelled {
                do {
                    _ = try await sendCommand(method, params: [colors[index], effect, duration])
                } catch {
                    if !Task.isCancelled {
                        log("\(name) error: \(error.localizedDescription)", level: .error)
                    }
                }
                index = (index + 1) % colors.count
                try? await Task.sleep(nanoseconds: Self.effectInterval)
            }
        }
    }

    func startPoliceMode() {
        runColorLoop(name: "Police",
                     colors: [0xFF0000, 0x0000FF],
                     effect: "sudden",
                     duration: 0)
    }

    func startRainbowMode() {
        runColorLoop(name: "Rainbow",
                     colors: [0xFF0000, 0xFF8000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0x8000FF],
                     effect: "smooth",
                     duration: 500)
    }
}
