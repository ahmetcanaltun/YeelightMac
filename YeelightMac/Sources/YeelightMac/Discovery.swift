//
//  Discovery.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import Foundation
import Network

class DeviceDiscovery: ObservableObject {
    @Published var discoveredDevices: [YeelightDevice] = []
    
    private var listener: NWListener?
    private var connection: NWConnection?
    private let multicastGroup = "239.255.255.250"
    private let port: NWEndpoint.Port = 1982
    private let queue = DispatchQueue(label: "com.yeelight.discovery")

    func startDiscovery() {
        // Send SSDP M-SEARCH
        sendMSearch()
        
        // Listen for responses (UDP) - simplified for time constraint
        // Real implementation usually involves binding to UDP port 1982 to listen for advertisements
        // For M-SEARCH responses, they come back to the source port of the request usually, 
        // or we can listen for periodic notifications.
        
        // Using a simpler approach: Broadcast and listen.
        setupListener()
    }
    
    private func sendMSearch() {
        // Yeelight Discovery Spec: UDP multicast to 239.255.255.250:1982
        let host = NWEndpoint.Host("239.255.255.250")
        let port = NWEndpoint.Port(integerLiteral: 1982)
        
        let message = """
        M-SEARCH * HTTP/1.1\r\n
        HOST: 239.255.255.250:1982\r\n
        MAN: "ssdp:discover"\r\n
        ST: wifi_bulb\r\n
        """
        
        let params = NWParameters.udp
        // Crucial for multicast
        params.allowLocalEndpointReuse = true
        
        let connection = NWConnection(host: host, port: port, using: params)
        
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                print("Discovery: Sending M-SEARCH...")
                connection.send(content: message.data(using: .utf8), completion: .contentProcessed({ error in
                    if let error = error {
                        print("Discovery Send Error: \(error)")
                    } else {
                        print("Discovery M-SEARCH sent.")
                    }
                    // Keep connection brief for send, usually we don't close immediately if we expect reply on same socket,
                    // but Yeelight usually unicasts response to our source port or multicasts advertisement.
                    // We will rely on the Listener for the response mainly.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                         connection.cancel()
                    }
                }))
            case .failed(let error):
                print("Discovery Connection Failed: \(error)")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func setupListener() {
        do {
             // We need to listen on the multicast port or a random port depending on how the device replies.
             // Yeelight replies to the source port of the M-SEARCH, OR broadcasts advertisements to 1982.
             // Best bet: Listen on 0.0.0.0:0 (random) for M-SEARCH replies if we sent from there (handled by send connection above if we kept it open),
             // AND listen on 1982 for advertisements.
             
             let params = NWParameters.udp
             params.allowLocalEndpointReuse = true
             
             // Create a listener for UDP 1982 (Standard SSDP/Yeelight port)
             self.listener = try NWListener(using: params, on: 1982)
             
             self.listener?.newConnectionHandler = { newConnection in
                 newConnection.start(queue: self.queue)
                 self.receive(on: newConnection)
             }
             
             self.listener?.stateUpdateHandler = { state in
                 print("Listener State: \(state)")
             }
             
             self.listener?.start(queue: queue)
             print("Discovery Listener started on port 1982")
        } catch {
            print("Failed to start listener: \(error)")
        }
    }
    
    private func receive(on connection: NWConnection) {
        connection.receiveMessage { (data, context, isComplete, error) in
            if let data = data, let message = String(data: data, encoding: .utf8) {
                self.parse(message)
            }
            if error == nil && !isComplete {
                self.receive(on: connection)
            }
        }
    }
    
    private func parse(_ message: String) {
        // Parse HTTP-like headers
        var headers: [String: String] = [:]
        let lines = message.split(separator: "\r\n")
        
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 {
                headers[parts[0].lowercased()] = parts[1]
            }
        }
        
        guard let location = headers["location"],
              let id = headers["id"] else { return }
        
        // Location format: yeelight://192.168.0.139:55443
        let ip = location.replacingOccurrences(of: "yeelight://", with: "").split(separator: ":")[0]
        
        // Check support
        let support = headers["support"]?.components(separatedBy: " ") ?? []
        let model = headers["model"]
        let name = headers["name"]
        
        let device = YeelightDevice(id: String(id), 
                                    ip: String(ip), 
                                    port: 55443, 
                                    name: name, 
                                    model: model, 
                                    support: support)
        
        DispatchQueue.main.async {
            if !self.discoveredDevices.contains(where: { $0.id == device.id }) {
                self.discoveredDevices.append(device)
            }
        }
    }
}
