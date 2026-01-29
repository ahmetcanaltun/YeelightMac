//
//  YeelightClient.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import Foundation
import Network
import Combine

class YeelightClient: ObservableObject {
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.yeelight.client")

    @Published var status: ConnectionStatus = .disconnected
    @Published var state: YeelightState = YeelightState()
    @Published var lastError: String? = nil
    @Published var logs: [String] = []

    private var responseHandlers: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var currentId: Int = 1

    let device: YeelightDevice
    private var isConnected = false
    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 5
    private var animationTask: Task<Void, Never>?
    
    // Throttle for slider commands (max ~5 commands per second)
    private var lastBrightnessTime: Date = .distantPast
    private var lastCtTime: Date = .distantPast
    private var lastBgBrightnessTime: Date = .distantPast
    private let throttleInterval: TimeInterval = 0.2  // 200ms between commands
    
    init(device: YeelightDevice) {
        self.device = device
    }
    
    func connect() {
        guard status != .connected && status != .connecting else { return }
        
        log("Connecting to \(device.ip):\(device.port)...")
        status = .connecting
        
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
            self.connection = nil
            self.connect()
        }
    }
    
    private func receiveNext() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] (data, _, isComplete, error) in
            guard let self = self else { return }
            
            if let error = error {
                self.log("Receive error: \(error)")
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
                // Check if response - dispatch to main queue for thread safety
                if let id = json["id"] as? Int {
                    DispatchQueue.main.async { [weak self] in
                        if let handler = self?.responseHandlers.removeValue(forKey: id) {
                            if let result = json["result"] as? [Any] {
                                handler(.success(["result": result]))
                            } else if let error = json["error"] as? [String: Any] {
                                let msg = error["message"] as? String ?? "Unknown error"
                                handler(.failure(NSError(domain: "Yeelight", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                                self?.lastError = msg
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
        return try await withCheckedThrowingContinuation { continuation in
            let id = nextId()

            let cmd: [String: Any] = [
                "id": id,
                "method": method,
                "params": params
            ]

            guard let data = try? JSONSerialization.data(withJSONObject: cmd, options: []),
                  let jsonString = String(data: data, encoding: .utf8) else {
                continuation.resume(throwing: NSError(domain: "App", code: -2, userInfo: [NSLocalizedDescriptionKey: "Encoding error"]))
                return
            }

            let payload = jsonString + "\r\n"
            let dataToSend = payload.data(using: .utf8)!

            // Thread-safe handler that only resumes once
            DispatchQueue.main.async { [weak self] in
                self?.responseHandlers[id] = { result in
                    continuation.resume(with: result)
                }
            }

            // Timeout mechanism - uses handler to ensure single resume
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                if let handler = self?.responseHandlers.removeValue(forKey: id) {
                    handler(.failure(NSError(domain: "App", code: -3, userInfo: [NSLocalizedDescriptionKey: "Timeout"])))
                }
            }

            connection?.send(content: dataToSend, completion: .contentProcessed({ [weak self] error in
                if let error = error {
                    self?.log("Send error: \(error)")
                    DispatchQueue.main.async {
                        if let handler = self?.responseHandlers.removeValue(forKey: id) {
                            handler(.failure(error))
                        }
                    }
                } else {
                    self?.log("TX: \(jsonString)")
                }
            }))
        }
    }

    private func nextId() -> Int {
        currentId += 1
        return currentId
    }
    
    private func log(_ msg: String) {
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
                let props = ["power", "bright", "ct", "rgb", "color_mode", "bg_power", "bg_bright", "bg_rgb", "bg_ct", "bg_lmode"]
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
                }
            } catch {
                log("Failed to refresh state: \(error)")
            }
        }
    }
    
    private func updateState(from params: [String: Any]) {
        DispatchQueue.main.async {
            var s = self.state
            
            if let p = params["power"] as? String { s.power = (p == "on") }
            if let b = params["bright"] as? String, let val = Int(b) { s.brightness = val }
            if let c = params["ct"] as? String, let val = Int(c) { s.ct = val }
            if let rgb = params["rgb"] as? String, let val = Int(rgb) { s.rgb = val }
            if let m = params["color_mode"] as? String, let val = Int(m) { s.colorMode = val }

            // BG
            if let p = params["bg_power"] as? String { s.bgPower = (p == "on") }
            if let b = params["bg_bright"] as? String, let val = Int(b) { s.bgBrightness = val }
            if let c = params["bg_ct"] as? String, let val = Int(c) { s.bgCt = val }
            if let rgb = params["bg_rgb"] as? String, let val = Int(rgb) { s.bgRgb = val }
            if let m = params["bg_lmode"] as? String, let val = Int(m) { s.bgMode = val }
            
            self.state = s
        }
    }
    
    // MARK: - User Intent Actions (Debounced in View Model usually, but methods here)
    
    func setPower(_ on: Bool) {
        state.power = on  // Update local state immediately for UI
        Task { try? await sendCommand("set_power", params: [on ? "on" : "off", "smooth", 500]) }
    }
    
    func setBrightness(_ val: Int) {
        let now = Date()
        guard now.timeIntervalSince(lastBrightnessTime) >= throttleInterval else { return }
        lastBrightnessTime = now
        Task { try? await sendCommand("set_bright", params: [val, "smooth", 300]) }
    }
    
    func setCt(_ val: Int) {
        let now = Date()
        guard now.timeIntervalSince(lastCtTime) >= throttleInterval else { return }
        lastCtTime = now
        Task { try? await sendCommand("set_ct_abx", params: [val, "smooth", 300]) }
    }
    
    func setRgb(_ val: Int) {
        Task { try? await sendCommand("set_rgb", params: [val, "smooth", 500]) }
    }

    // Background
    func setBgPower(_ on: Bool) {
        state.bgPower = on  // Update local state immediately for UI
        Task { try? await sendCommand("bg_set_power", params: [on ? "on" : "off", "smooth", 500]) }
    }
    
    func setBgBrightness(_ val: Int) {
        let now = Date()
        guard now.timeIntervalSince(lastBgBrightnessTime) >= throttleInterval else { return }
        lastBgBrightnessTime = now
        Task { try? await sendCommand("bg_set_bright", params: [val, "smooth", 300]) }
    }
    
    func setBgCt(_ val: Int) {
        Task { try? await sendCommand("bg_set_ct_abx", params: [val, "smooth", 500]) }
    }
    
    func setBgRgb(_ val: Int) {
        Task { try? await sendCommand("bg_set_rgb", params: [val, "smooth", 500]) }
    }

    // MARK: - Animation Effects

    func stopAnimation() {
        animationTask?.cancel()
        animationTask = nil
    }

    func startPoliceMode() {
        stopAnimation()
        animationTask = Task { @MainActor in
            let red = 16711680    // 0xFF0000
            let blue = 255        // 0x0000FF
            var isRed = true

            while !Task.isCancelled {
                let color = isRed ? red : blue
                try? await sendCommand("set_rgb", params: [color, "sudden", 0])
                isRed.toggle()
                try? await Task.sleep(nanoseconds: 300_000_000) // 300ms
            }
        }
    }

    func startRainbowMode() {
        stopAnimation()
        animationTask = Task { @MainActor in
            let colors = [
                16711680,  // Red     0xFF0000
                16744448,  // Orange  0xFF8000
                16776960,  // Yellow  0xFFFF00
                65280,     // Green   0x00FF00
                65535,     // Cyan    0x00FFFF
                255,       // Blue    0x0000FF
                8388863    // Purple  0x8000FF
            ]
            var index = 0

            while !Task.isCancelled {
                try? await sendCommand("set_rgb", params: [colors[index], "smooth", 500])
                index = (index + 1) % colors.count
                try? await Task.sleep(nanoseconds: 800_000_000) // 800ms
            }
        }
    }
}
