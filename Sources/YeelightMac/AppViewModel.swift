//
//  AppViewModel.swift
//  YeelightMac
//

import SwiftUI
import Combine
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "AppViewModel")

class AppViewModel: ObservableObject {
    @Published var discovery = DeviceDiscovery()
    @Published var client: YeelightClient?
    @Published var selectedDevice: YeelightDevice?
    @Published var isSearching = true

    private var bag = Set<AnyCancellable>()
    private let lastDeviceIPKey = "lastDeviceIP"
    private let savedDevicesKey = "savedDevices"
    private var retryTimer: Timer?

    init() {
        // Load saved devices from UserDefaults. Nothing is seeded: devices come
        // from SSDP discovery or the manual IP field in Settings.
        loadSavedDevices()

        // Auto-connect to saved device immediately if available
        let savedIP = UserDefaults.standard.string(forKey: lastDeviceIPKey)
        if let device = discovery.discoveredDevices.first(where: { $0.ip == savedIP }) ?? discovery.discoveredDevices.first {
            selectDevice(device)
        }

        isSearching = discovery.discoveredDevices.isEmpty
        startDiscoveryLoop()
        observeWidgetIntents()
    }

    /// The widget runs in its own process and cannot reach the light, so its
    /// intents only post a request. This is the half that actually performs it.
    private func observeWidgetIntents() {
        let center = DistributedNotificationCenter.default()

        center.addObserver(forName: WidgetBridge.Notification.toggle,
                           object: nil, queue: .main) { [weak self] _ in
            guard let client = self?.client else { return }
            client.setPower(!client.state.power)
            logger.info("Widget requested power toggle")
        }

        center.addObserver(forName: WidgetBridge.Notification.setBrightness,
                           object: nil, queue: .main) { [weak self] note in
            guard let client = self?.client,
                  let value = note.userInfo?["brightness"] as? Int else { return }
            client.setBrightness(value)
            logger.info("Widget requested brightness \(value)")
        }
    }

    deinit {
        retryTimer?.invalidate()
        retryTimer = nil
        client?.disconnect()
        bag.removeAll()
        logger.info("AppViewModel deinitialized")
    }

    private func loadSavedDevices() {
        guard let data = UserDefaults.standard.data(forKey: savedDevicesKey),
              let devices = try? JSONDecoder().decode([YeelightDevice].self, from: data) else {
            return
        }
        for device in devices {
            if !discovery.discoveredDevices.contains(where: { $0.ip == device.ip }) {
                discovery.discoveredDevices.append(device)
            }
        }
        logger.debug("Loaded \(devices.count) saved devices")
    }

    private func saveDevices() {
        let devicesToSave = discovery.discoveredDevices
        if let data = try? JSONEncoder().encode(devicesToSave) {
            UserDefaults.standard.set(data, forKey: savedDevicesKey)
            logger.debug("Saved \(devicesToSave.count) devices")
        }
    }

    private func startDiscoveryLoop() {
        isSearching = true
        discovery.startDiscovery()

        // Auto-connect when device found
        discovery.$discoveredDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                guard let self = self else { return }
                self.isSearching = devices.isEmpty && self.selectedDevice == nil

                // Connect to first device or previously used device
                if self.selectedDevice == nil, !devices.isEmpty {
                    let savedIP = UserDefaults.standard.string(forKey: self.lastDeviceIPKey)
                    if let device = devices.first(where: { $0.ip == savedIP }) ?? devices.first {
                        self.selectDevice(device)
                    }
                }

                // Save newly discovered devices
                self.saveDevices()
            }
            .store(in: &bag)

        // Retry discovery every 5 seconds if no device connected
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // Only retry if not connected to any device
            if self.client?.status != .connected {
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
        logger.info("Selected device: \(device.displayName)")
    }

    func rescan() {
        selectedDevice = nil
        client?.disconnect()
        client = nil
        discovery.discoveredDevices.removeAll()
        isSearching = true
        discovery.startDiscovery()
        logger.info("Rescanning for devices")
    }

    func connectManual(ip: String) {
        guard !ip.isEmpty else { return }
        let device = YeelightDevice(id: ip, ip: ip, port: 55443, name: "Manual (\(ip))")
        if !discovery.discoveredDevices.contains(where: { $0.ip == ip }) {
            discovery.discoveredDevices.append(device)
            saveDevices()
        }
        selectDevice(device)
        logger.info("Manual connection to: \(ip)")
    }

    func removeDevice(_ device: YeelightDevice) {
        discovery.discoveredDevices.removeAll { $0.ip == device.ip }
        if selectedDevice?.ip == device.ip {
            client?.disconnect()
            client = nil
            selectedDevice = nil
            // Auto-select next available device
            if let nextDevice = discovery.discoveredDevices.first {
                selectDevice(nextDevice)
            }
        }
        saveDevices()
        logger.info("Removed device: \(device.displayName)")
    }
}
