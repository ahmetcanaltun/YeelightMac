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

    /// One connection per usable interface. A Mac docked over Ethernet while
    /// also on Wi-Fi has two interfaces on the same subnet, and a single
    /// multicast send goes out of whichever one the routing table picks —
    /// which is frequently not the one the lights are reachable on.
    private var connections: [NWConnection] = []
    private let queue = DispatchQueue(label: "com.yeelight.discovery")
    private var isSearching = false
    private var timeoutWorkItem: DispatchWorkItem?

    private let pathMonitor = NWPathMonitor()
    private var availableInterfaces: [NWInterface] = []

    private static let mSearch = """
    M-SEARCH * HTTP/1.1\r
    HOST: 239.255.255.250:1982\r
    MAN: "ssdp:discover"\r
    ST: wifi_bulb\r\n
    """

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            // Wired and Wi-Fi only; loopback or a VPN tunnel will never see a bulb.
            self?.availableInterfaces = path.availableInterfaces.filter {
                $0.type == .wifi || $0.type == .wiredEthernet
            }
        }
        pathMonitor.start(queue: queue)
    }

    deinit {
        pathMonitor.cancel()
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
        connections.forEach { $0.cancel() }
        connections.removeAll()
        isSearching = false
    }

    private func sendMSearch() {
        connections.forEach { $0.cancel() }
        connections.removeAll()

        // If the monitor has not reported yet, fall back to a single default-routed
        // send rather than skipping discovery entirely.
        let targets: [NWInterface?] = availableInterfaces.isEmpty ? [nil] : availableInterfaces

        for interface in targets {
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            params.requiredInterface = interface

            let connection = NWConnection(
                host: NWEndpoint.Host("239.255.255.250"),
                port: NWEndpoint.Port(integerLiteral: 1982),
                using: params
            )

            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self = self, let connection = connection else { return }
                switch state {
                case .ready:
                    let name = interface?.name ?? "default"
                    logger.debug("Sending M-SEARCH on \(name, privacy: .public)")
                    connection.send(content: Self.mSearch.data(using: .utf8), completion: .contentProcessed({ error in
                        if let error = error {
                            logger.error("Send error on \(name, privacy: .public): \(error.localizedDescription)")
                        }
                    }))
                    self.receiveResponses(on: connection)
                case .failed(let error):
                    logger.error("Discovery connection failed: \(error.localizedDescription)")
                default:
                    break
                }
            }

            connection.start(queue: queue)
            connections.append(connection)
        }

        // Stop after 3 seconds
        timeoutWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.stopDiscovery()
        }
        timeoutWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: workItem)
    }

    private func receiveResponses(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, isComplete, error in
            guard let self = self, let connection = connection else { return }

            if let error = error {
                // Don't log cancellation errors
                if (error as NSError).code != 89 { // ECANCELED
                    logger.error("Receive error: \(error.localizedDescription)")
                }
                return
            }

            if let data = data, let message = String(data: data, encoding: .utf8) {
                self.parse(message)
            }

            if !isComplete, connection.state == .ready {
                self.receiveResponses(on: connection)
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
            if let index = self.discoveredDevices.firstIndex(where: { $0.ip == device.ip }) {
                // Already known — refresh the liveness timestamp and whatever
                // capabilities the device reported this time round.
                self.discoveredDevices[index].lastSeen = Date()
                self.discoveredDevices[index].support = device.support
            } else {
                logger.info("Found device: \(device.displayName) at \(device.ip)")
                self.discoveredDevices.append(device)
            }
        }
    }
}
