//
//  YeelightClientTests.swift
//  YeelightMacTests
//

import XCTest
@testable import YeelightMac

final class YeelightClientTests: XCTestCase {

    // MARK: - YeelightDevice Tests

    func testDeviceDisplayName_WithName() {
        let device = YeelightDevice(id: "test", ip: "192.168.1.100", port: 55443, name: "My Light")
        XCTAssertEqual(device.displayName, "My Light")
    }

    func testDeviceDisplayName_WithoutName() {
        let device = YeelightDevice(id: "test", ip: "192.168.1.100", port: 55443, name: nil)
        XCTAssertEqual(device.displayName, "192.168.1.100")
    }

    func testDeviceDisplayName_WithEmptyName() {
        let device = YeelightDevice(id: "test", ip: "192.168.1.100", port: 55443, name: "")
        XCTAssertEqual(device.displayName, "192.168.1.100")
    }

    func testDeviceSupportsMethod() {
        let device = YeelightDevice(
            id: "test",
            ip: "192.168.1.100",
            port: 55443,
            name: "Test",
            support: ["set_power", "set_bright", "set_ct_abx"]
        )

        XCTAssertTrue(device.supports("set_power"))
        XCTAssertTrue(device.supports("set_bright"))
        XCTAssertFalse(device.supports("set_rgb"))
    }

    func testDeviceEquality() {
        let device1 = YeelightDevice(id: "same_id", ip: "192.168.1.100", port: 55443)
        let device2 = YeelightDevice(id: "same_id", ip: "192.168.1.101", port: 55443)
        let device3 = YeelightDevice(id: "different_id", ip: "192.168.1.100", port: 55443)

        XCTAssertEqual(device1, device2) // Same ID
        XCTAssertNotEqual(device1, device3) // Different ID
    }

    func testDeviceCodable() throws {
        let device = YeelightDevice(
            id: "test_id",
            ip: "192.168.1.100",
            port: 55443,
            name: "Test Light",
            model: "lamp15",
            support: ["set_power", "set_bright"]
        )

        let encoded = try JSONEncoder().encode(device)
        let decoded = try JSONDecoder().decode(YeelightDevice.self, from: encoded)

        XCTAssertEqual(device.id, decoded.id)
        XCTAssertEqual(device.ip, decoded.ip)
        XCTAssertEqual(device.port, decoded.port)
        XCTAssertEqual(device.name, decoded.name)
        XCTAssertEqual(device.model, decoded.model)
        XCTAssertEqual(device.support, decoded.support)
    }

    // MARK: - YeelightState Tests

    func testDefaultState() {
        let state = YeelightState()

        XCTAssertFalse(state.power)
        XCTAssertEqual(state.brightness, 50)
        XCTAssertEqual(state.ct, 4000)
        XCTAssertNil(state.rgb)
        XCTAssertEqual(state.colorMode, 2)
        XCTAssertFalse(state.bgPower)
        XCTAssertEqual(state.bgBrightness, 50)
    }

    // MARK: - ConnectionStatus Tests

    func testConnectionStatusRawValues() {
        XCTAssertEqual(ConnectionStatus.disconnected.rawValue, "Offline")
        XCTAssertEqual(ConnectionStatus.connecting.rawValue, "Connecting...")
        XCTAssertEqual(ConnectionStatus.connected.rawValue, "Connected")
        XCTAssertEqual(ConnectionStatus.error.rawValue, "Error")
    }

    // MARK: - YeelightError Tests

    func testYeelightErrorDescriptions() {
        let encodingError = YeelightError.encodingFailed
        XCTAssertEqual(encodingError.errorDescription, "Failed to encode command")

        let timeoutError = YeelightError.timeout
        XCTAssertEqual(timeoutError.errorDescription, "Command timed out")

        let connectionError = YeelightError.connectionFailed("Network unreachable")
        XCTAssertEqual(connectionError.errorDescription, "Connection failed: Network unreachable")

        let commandError = YeelightError.commandFailed("Invalid params")
        XCTAssertEqual(commandError.errorDescription, "Command failed: Invalid params")
    }
}

// MARK: - Mock Tests (Integration)

final class YeelightClientIntegrationTests: XCTestCase {

    func testClientInitialization() {
        let device = YeelightDevice(id: "test", ip: "127.0.0.1", port: 55443, name: "Test")
        let client = YeelightClient(device: device)

        XCTAssertEqual(client.device.id, "test")
        XCTAssertEqual(client.status, .disconnected)
        XCTAssertFalse(client.stateLoaded)
        XCTAssertTrue(client.logs.isEmpty)
    }

    func testClientStateUpdates() {
        let device = YeelightDevice(id: "test", ip: "127.0.0.1", port: 55443, name: "Test")
        let client = YeelightClient(device: device)

        // Simulate state changes
        client.setPower(true)
        XCTAssertTrue(client.state.power)

        client.setPower(false)
        XCTAssertFalse(client.state.power)
    }

    func testClientBrightnessUpdate() {
        let device = YeelightDevice(id: "test", ip: "127.0.0.1", port: 55443, name: "Test")
        let client = YeelightClient(device: device)

        client.setBrightness(75)
        XCTAssertEqual(client.state.brightness, 75)
    }

    func testClientColorTemperatureUpdate() {
        let device = YeelightDevice(id: "test", ip: "127.0.0.1", port: 55443, name: "Test")
        let client = YeelightClient(device: device)

        client.setCt(5000)
        XCTAssertEqual(client.state.ct, 5000)
    }

    func testClientBackgroundLightUpdates() {
        let device = YeelightDevice(id: "test", ip: "127.0.0.1", port: 55443, name: "Test")
        let client = YeelightClient(device: device)

        client.setBgPower(true)
        XCTAssertTrue(client.state.bgPower)

        client.setBgBrightness(60)
        XCTAssertEqual(client.state.bgBrightness, 60)

        client.setBgRgb(0xFF0000)
        XCTAssertEqual(client.state.bgRgb, 0xFF0000)
    }

    /// Regression: the id counter used to be incremented without synchronisation,
    /// so concurrent commands could share an id and collide in `responseHandlers`.
    func testCommandIdsAreUniqueUnderConcurrency() {
        let device = YeelightDevice(id: "test", ip: "127.0.0.1", port: 55443, name: "Test")
        let client = YeelightClient(device: device)

        let iterations = 500
        let lock = NSLock()
        var ids: [Int] = []

        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            let id = client.nextId()
            lock.lock()
            ids.append(id)
            lock.unlock()
        }

        XCTAssertEqual(ids.count, iterations)
        XCTAssertEqual(Set(ids).count, iterations, "command ids must never repeat")
    }
}
