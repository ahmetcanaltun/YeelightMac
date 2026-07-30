//
//  AppViewModel.swift
//  YeelightMac
//

import SwiftUI
import Combine
import YeelightKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "AppViewModel")

@MainActor
final class AppViewModel: ObservableObject {

    @Published private(set) var devices: [YeelightDevice] = []
    @Published private(set) var controller: LightController?
    @Published private(set) var selectedDevice: YeelightDevice?
    @Published private(set) var isSearching = true

    private let lastDeviceIPKey = "lastDeviceIP"
    private let savedDevicesKey = "savedDevices"

    private let discovery = YeelightDiscovery()
    private var retryTask: Task<Void, Never>?

    init() {
        // Devices come from discovery or the manual IP field; nothing is seeded.
        loadSavedDevices()

        let saved = UserDefaults.standard.string(forKey: lastDeviceIPKey)
        if let device = devices.first(where: { $0.host == saved }) ?? devices.first {
            select(device)
        }

        isSearching = devices.isEmpty
        startDiscoveryLoop()
        observeWidgetIntents()
    }

    deinit {
        retryTask?.cancel()
    }

    // MARK: - Discovery

    private func startDiscoveryLoop() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanOnce()
                // Sweep often while nothing is connected, then keep a slow beat:
                // devices drift on and off the network either way.
                let connected = self?.controller?.status == .connected
                try? await Task.sleep(for: .seconds(connected ? 60 : 5))
            }
        }
    }

    /// One discovery sweep. Rediscovering a known device refreshes what it
    /// reports rather than duplicating it.
    private func scanOnce() async {
        for await device in discovery.devices() {
            if let index = devices.firstIndex(where: { $0.host == device.host }) {
                devices[index] = device
            } else {
                logger.info("Found \(device.displayName) at \(device.host)")
                devices.append(device)
            }
        }
        isSearching = false
        saveDevices()

        if selectedDevice == nil, let first = devices.first {
            let saved = UserDefaults.standard.string(forKey: lastDeviceIPKey)
            select(devices.first { $0.host == saved } ?? first)
        }
    }

    func rescan() {
        selectedDevice = nil
        controller?.disconnect()
        controller = nil
        devices.removeAll()
        isSearching = true
        startDiscoveryLoop()
    }

    // MARK: - Selection

    func select(_ device: YeelightDevice) {
        // Disconnecting first matters: the device accepts only four connections
        // and leaving one behind on every switch exhausts them.
        controller?.disconnect()
        selectedDevice = device

        let controller = LightController(device: device)
        self.controller = controller
        controller.connect()

        UserDefaults.standard.set(device.host, forKey: lastDeviceIPKey)
        logger.info("Selected \(device.displayName)")
    }

    func connectManually(to address: String) {
        let host = address.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }

        // A hand-entered device advertises no capabilities, so its empty support
        // set is read as "unknown" and nothing is ruled out in the UI.
        let device = YeelightDevice(id: host, host: host)
        if !devices.contains(where: { $0.host == host }) {
            devices.append(device)
            saveDevices()
        }
        select(device)
    }

    func remove(_ device: YeelightDevice) {
        devices.removeAll { $0.host == device.host }
        if selectedDevice?.host == device.host {
            controller?.disconnect()
            controller = nil
            selectedDevice = nil
            if let next = devices.first { select(next) }
        }
        saveDevices()
        logger.info("Removed \(device.displayName)")
    }

    // MARK: - Persistence

    private func loadSavedDevices() {
        guard let data = UserDefaults.standard.data(forKey: savedDevicesKey),
              let saved = try? JSONDecoder().decode([YeelightDevice].self, from: data) else {
            return
        }
        devices = saved
        logger.debug("Loaded \(saved.count) saved devices")
    }

    private func saveDevices() {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        UserDefaults.standard.set(data, forKey: savedDevicesKey)
    }

    // MARK: - Widget

    /// The widget runs in its own process and cannot reach the light, so its
    /// intents only post a request. This is the half that performs it.
    private func observeWidgetIntents() {
        let center = DistributedNotificationCenter.default()

        center.addObserver(forName: WidgetBridge.Notification.toggle,
                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let controller = self?.controller else { return }
                controller.setPower(!controller.state.isOn)
            }
        }

        center.addObserver(forName: WidgetBridge.Notification.setBrightness,
                           object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let controller = self?.controller,
                      let value = note.userInfo?["brightness"] as? Int else { return }
                controller.setBrightness(value)
            }
        }
    }
}
