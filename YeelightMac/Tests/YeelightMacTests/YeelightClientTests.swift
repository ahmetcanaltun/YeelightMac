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

// MARK: - Colour Conversion

final class ColorConversionTests: XCTestCase {

    func testPrimaryColorsRoundTripExactly() {
        // Fully saturated primaries sit exactly on the hue wheel boundaries.
        let cases: [(hue: Double, rgb: Int)] = [
            (0.0, 0xFF0000),        // red
            (1.0 / 3.0, 0x00FF00),  // green
            (2.0 / 3.0, 0x0000FF)   // blue
        ]

        for c in cases {
            XCTAssertEqual(ColorConversion.rgb(hue: c.hue, saturation: 1.0), c.rgb,
                           "hue \(c.hue) should map to \(String(c.rgb, radix: 16))")
        }
    }

    func testZeroSaturationIsWhiteRegardlessOfHue() {
        for hue in stride(from: 0.0, through: 1.0, by: 0.25) {
            XCTAssertEqual(ColorConversion.rgb(hue: hue, saturation: 0), 0xFFFFFF)
        }
    }

    func testHueSaturationRoundTrip() {
        // Converting to RGB and back must land on the original values within
        // the precision an 8-bit-per-channel encoding can preserve.
        for hueStep in 0..<24 {
            let hue = Double(hueStep) / 24.0
            for saturation in [0.25, 0.5, 0.75, 1.0] {
                let packed = ColorConversion.rgb(hue: hue, saturation: saturation)
                let back = ColorConversion.hueSaturation(fromRGB: packed)

                XCTAssertEqual(back.saturation, saturation, accuracy: 0.01,
                               "saturation drifted for hue \(hue)")
                // Hue is meaningless at zero saturation and wraps at 1.0.
                let delta = min(abs(back.hue - hue), 1 - abs(back.hue - hue))
                XCTAssertLessThan(delta, 0.01, "hue drifted for hue \(hue) sat \(saturation)")
            }
        }
    }

    func testOutOfRangeInputsAreClamped() {
        XCTAssertEqual(ColorConversion.rgb(hue: -1, saturation: 2), 0xFF0000)
        XCTAssertEqual(ColorConversion.rgb(hue: 2, saturation: -1), 0xFFFFFF)
    }

    func testBlackHasNoSaturation() {
        let result = ColorConversion.hueSaturation(fromRGB: 0x000000)
        XCTAssertEqual(result.saturation, 0)
        XCTAssertEqual(result.hue, 0)
    }
}

// MARK: - Slider Mapping

final class SliderValueTests: XCTestCase {

    // The thumb is 22pt wide and travels over `width - 22`, so the pointer has
    // to be mapped through the same inset or the thumb lags behind the cursor.
    private let width: CGFloat = 222 // 200pt of travel + thumb

    func testThumbCentreTracksPointer() {
        XCTAssertEqual(sliderValue(at: 11, width: width), 0.0, accuracy: 0.0001)
        XCTAssertEqual(sliderValue(at: 111, width: width), 0.5, accuracy: 0.0001)
        XCTAssertEqual(sliderValue(at: 211, width: width), 1.0, accuracy: 0.0001)
    }

    func testValueIsClampedToUnitRange() {
        XCTAssertEqual(sliderValue(at: -50, width: width), 0.0)
        XCTAssertEqual(sliderValue(at: 9999, width: width), 1.0)
    }

    func testDegenerateWidthDoesNotDivideByZero() {
        XCTAssertEqual(sliderValue(at: 5, width: 0), 0.0)
        XCTAssertEqual(sliderValue(at: 5, width: 22), 0.0)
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
