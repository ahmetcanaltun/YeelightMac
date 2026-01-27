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
    @Published var manualIP: String = ""

    private var bag = Set<AnyCancellable>()
    private let lastDeviceIPKey = "lastDeviceIP"

    init() {
        discovery.startDiscovery()

        // Auto-select first discovered device
        discovery.$discoveredDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                guard let self = self else { return }
                if self.selectedDevice == nil, let first = devices.first {
                    self.selectDevice(first)
                }
            }
            .store(in: &bag)

        // Restore last used device IP
        if let savedIP = UserDefaults.standard.string(forKey: lastDeviceIPKey), !savedIP.isEmpty {
            manualIP = savedIP
            connectManual(ip: savedIP)
        }
    }

    func selectDevice(_ device: YeelightDevice) {
        client?.disconnect()
        selectedDevice = device
        client = YeelightClient(device: device)
        client?.connect()

        // Save for next launch
        UserDefaults.standard.set(device.ip, forKey: lastDeviceIPKey)
    }

    func connectManual(ip: String) {
        guard !ip.isEmpty else { return }
        let device = YeelightDevice(id: ip, ip: ip, port: 55443, name: "Manual (\(ip))")
        selectDevice(device)
    }

    func refresh() {
        discovery.startDiscovery()
        client?.refreshState()
    }
}
