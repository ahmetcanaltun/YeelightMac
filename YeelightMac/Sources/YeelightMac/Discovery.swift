//
//  Discovery.swift
//  YeelightMac
//

import Foundation
import Network

class DeviceDiscovery: ObservableObject {
    @Published var discoveredDevices: [YeelightDevice] = []

    private var connection: NWConnection?
    private var responseConnection: NWConnection?
    private let queue = DispatchQueue(label: "com.yeelight.discovery")
    private var isSearching = false

    func startDiscovery() {
        guard !isSearching else { return }
        isSearching = true
        print("[Discovery] Starting...")
        sendMSearch()
    }

    private func sendMSearch() {
        let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1982\r\nMAN: \"ssdp:discover\"\r\nST: wifi_bulb\r\n"

        let host = NWEndpoint.Host("239.255.255.250")
        let port = NWEndpoint.Port(integerLiteral: 1982)

        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true

        connection = NWConnection(host: host, port: port, using: params)

        connection?.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                print("[Discovery] Connection ready, sending M-SEARCH...")
                self?.connection?.send(content: message.data(using: .utf8), completion: .contentProcessed({ error in
                    if let error = error {
                        print("[Discovery] Send error: \(error)")
                    } else {
                        print("[Discovery] M-SEARCH sent successfully")
                    }
                }))
                // Listen for responses on the same connection
                self?.receiveResponses()
            case .failed(let error):
                print("[Discovery] Connection failed: \(error)")
                self?.isSearching = false
            case .cancelled:
                self?.isSearching = false
            default:
                break
            }
        }

        connection?.start(queue: queue)

        // Stop after 3 seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.connection?.cancel()
            self?.connection = nil
            self?.isSearching = false
        }
    }

    private func receiveResponses() {
        connection?.receiveMessage { [weak self] data, _, isComplete, error in
            guard let self = self else { return }

            if let error = error {
                print("[Discovery] Receive error: \(error)")
                return
            }

            if let data = data, let message = String(data: data, encoding: .utf8) {
                print("[Discovery] Received response:\n\(message)")
                self.parse(message)
            }

            // Keep receiving
            if !isComplete {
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

        print("[Discovery] Parsed headers: \(headers)")

        guard let location = headers["location"] else {
            print("[Discovery] No location header found")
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
                print("[Discovery] Found device: \(device.displayName) at \(device.ip)")
                self.discoveredDevices.append(device)
            }
        }
    }
}
