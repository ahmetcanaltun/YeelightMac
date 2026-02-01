//
//  Discovery.swift
//  YeelightMac
//

import Foundation
import Network
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "Discovery")

class DeviceDiscovery: ObservableObject {
    @Published var discoveredDevices: [YeelightDevice] = []

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.yeelight.discovery")
    private var isSearching = false
    private var timeoutWorkItem: DispatchWorkItem?

    deinit {
        stopDiscovery()
        logger.info("DeviceDiscovery deinitialized")
    }

    func startDiscovery() {
        guard !isSearching else { return }
        isSearching = true
        logger.info("Starting discovery...")
        sendMSearch()
    }

    func stopDiscovery() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection?.cancel()
        connection = nil
        isSearching = false
    }

    private func sendMSearch() {
        // Cancel any existing connection first
        connection?.cancel()
        connection = nil

        let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1982\r\nMAN: \"ssdp:discover\"\r\nST: wifi_bulb\r\n"

        let host = NWEndpoint.Host("239.255.255.250")
        let port = NWEndpoint.Port(integerLiteral: 1982)

        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true

        connection = NWConnection(host: host, port: port, using: params)

        connection?.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                logger.debug("Connection ready, sending M-SEARCH...")
                self.connection?.send(content: message.data(using: .utf8), completion: .contentProcessed({ error in
                    if let error = error {
                        logger.error("Send error: \(error.localizedDescription)")
                    } else {
                        logger.debug("M-SEARCH sent successfully")
                    }
                }))
                // Listen for responses on the same connection
                self.receiveResponses()
            case .failed(let error):
                logger.error("Connection failed: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.isSearching = false
                }
            case .cancelled:
                DispatchQueue.main.async {
                    self.isSearching = false
                }
            default:
                break
            }
        }

        connection?.start(queue: queue)

        // Stop after 3 seconds
        timeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.stopDiscovery()
        }
        timeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: workItem)
    }

    private func receiveResponses() {
        guard let conn = connection else { return }

        conn.receiveMessage { [weak self] data, _, isComplete, error in
            guard let self = self, self.connection != nil else { return }

            if let error = error {
                // Don't log cancellation errors
                if (error as NSError).code != 89 { // ECANCELED
                    logger.error("Receive error: \(error.localizedDescription)")
                }
                return
            }

            if let data = data, let message = String(data: data, encoding: .utf8) {
                logger.debug("Received response")
                self.parse(message)
            }

            // Keep receiving only if not complete and connection still active
            if !isComplete && self.connection != nil {
                self.receiveResponses()
            }
        }
    }

    private func parse(_ message: String) {
        var headers: [String: String] = [:]
        let lines = message.components(separatedBy: "\r\n")

        for line in lines {
            if let colonIndex = line.firstIndex(of: ":") {
                let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        guard let location = headers["location"] else {
            logger.warning("No location header found in response")
            return
        }

        // Location format: yeelight://192.168.1.100:55443
        let cleanLocation = location.replacingOccurrences(of: "yeelight://", with: "")
        let parts = cleanLocation.split(separator: ":")
        guard parts.count >= 1 else { return }

        let ip = String(parts[0])
        let port = parts.count > 1 ? (UInt16(parts[1]) ?? 55443) : 55443
        let id = headers["id"] ?? ip
        let model = headers["model"]
        let name = headers["name"] ?? model ?? "Yeelight"
        let support = headers["support"]?.components(separatedBy: " ") ?? []

        let device = YeelightDevice(
            id: id,
            ip: ip,
            port: port,
            name: name,
            model: model,
            support: support
        )

        DispatchQueue.main.async {
            if !self.discoveredDevices.contains(where: { $0.ip == device.ip }) {
                logger.info("Found device: \(device.displayName) at \(device.ip)")
                self.discoveredDevices.append(device)
            }
        }
    }
}
