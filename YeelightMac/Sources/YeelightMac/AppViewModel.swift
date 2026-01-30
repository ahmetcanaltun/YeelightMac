//
//  AppViewModel.swift
//  YeelightMac
//

import SwiftUI
import Combine

class AppViewModel: ObservableObject {
    @Published var discovery = DeviceDiscovery()
    @Published var client: YeelightClient?
    @Published var selectedDevice: YeelightDevice?
    @Published var isSearching = true

    private var bag = Set<AnyCancellable>()
    private let lastDeviceIPKey = "lastDeviceIP"
    private var retryTimer: Timer?

    init() {
        // Add known devices immediately as fallback
        let knownIPs = ["192.168.0.139", "192.168.0.212"]
        for ip in knownIPs {
            let device = YeelightDevice(id: ip, ip: ip, port: 55443, name: "Yeelight (\(ip))")
            discovery.discoveredDevices.append(device)
        }
        
        // Auto-connect to saved or first device immediately
        let savedIP = UserDefaults.standard.string(forKey: lastDeviceIPKey)
        if let device = discovery.discoveredDevices.first(where: { $0.ip == savedIP }) ?? discovery.discoveredDevices.first {
            selectDevice(device)
        }
        
        isSearching = false
        startDiscoveryLoop()
    }

    private func startDiscoveryLoop() {
        isSearching = true
        discovery.startDiscovery()

        // Auto-connect when device found
        discovery.$discoveredDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                guard let self = self else { return }
                self.isSearching = devices.isEmpty

                // Connect to first device or previously used device
                if self.selectedDevice == nil, !devices.isEmpty {
                    let savedIP = UserDefaults.standard.string(forKey: self.lastDeviceIPKey)
                    let device = devices.first { $0.ip == savedIP } ?? devices.first!
                    self.selectDevice(device)
                }
            }
            .store(in: &bag)

        // Retry discovery every 5 seconds if no device found
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.discovery.discoveredDevices.isEmpty {
                self.discovery.startDiscovery()
            }
        }
    }

    func selectDevice(_ device: YeelightDevice) {
        client?.disconnect()
        selectedDevice = device
        client = YeelightClient(device: device)
        client?.connect()
        UserDefaults.standard.set(device.ip, forKey: lastDeviceIPKey)
    }

    func rescan() {
        selectedDevice = nil
        client?.disconnect()
        client = nil
        discovery.discoveredDevices.removeAll()
        isSearching = true
        discovery.startDiscovery()
    }

    func connectManual(ip: String) {
        guard !ip.isEmpty else { return }
        let device = YeelightDevice(id: ip, ip: ip, port: 55443, name: "Manual (\(ip))")
        if !discovery.discoveredDevices.contains(where: { $0.ip == ip }) {
            discovery.discoveredDevices.append(device)
        }
        selectDevice(device)
    }
}
