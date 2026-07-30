import XCTest
import YeelightKit
@testable import YeelightMac

/// The app-side flattening of the library's deliberately optional state.
final class LightStateTests: XCTestCase {

    func testAppliesEveryValueTheDeviceReported() {
        let snapshot = YeelightState(properties: [
            "power": "on", "bright": "80", "ct": "5000",
            "bg_power": "on", "bg_bright": "40", "bg_rgb": "16711680"
        ])
        let state = LightState().merging(snapshot, ignoringSliders: false)

        XCTAssertTrue(state.isOn)
        XCTAssertEqual(state.brightness, 80)
        XCTAssertEqual(state.colorTemperature, 5000)
        XCTAssertTrue(state.backgroundIsOn)
        XCTAssertEqual(state.backgroundBrightness, 40)
        XCTAssertEqual(state.backgroundRGB, 0xFF0000)
    }

    /// A value the device did not report must not reset the control to a default.
    func testUnreportedValuesAreLeftAlone() {
        var existing = LightState()
        existing.brightness = 70
        existing.colorTemperature = 3000

        let state = existing.merging(YeelightState(properties: ["power": "on"]),
                                     ignoringSliders: false)

        XCTAssertTrue(state.isOn)
        XCTAssertEqual(state.brightness, 70)
        XCTAssertEqual(state.colorTemperature, 3000)
    }

    /// While a slider is being dragged, incoming device state must not yank it.
    func testSliderValuesAreFrozenWhileEditing() {
        var existing = LightState()
        existing.brightness = 70
        existing.backgroundBrightness = 20

        let snapshot = YeelightState(properties: [
            "bright": "5", "bg_bright": "5", "ct": "1700", "power": "on"
        ])
        let state = existing.merging(snapshot, ignoringSliders: true)

        XCTAssertEqual(state.brightness, 70, "the drag must win over the device")
        XCTAssertEqual(state.backgroundBrightness, 20)
        XCTAssertEqual(state.colorTemperature, 4000, "unchanged default, not the device's 1700")
        XCTAssertTrue(state.isOn, "power is not a slider and should still apply")
    }

    /// Regression: a light bar reports the device-level `power` as on whenever
    /// its ambient light is lit, so the main light has to come from `main_power`.
    func testMainPowerDecidesTheToggle() {
        let snapshot = YeelightState(properties: ["power": "on", "main_power": "off"])
        XCTAssertFalse(LightState().merging(snapshot, ignoringSliders: false).isOn)
    }
}

final class ConnectionStatusTests: XCTestCase {

    func testRawValuesAreTheLocalizationKeys() {
        XCTAssertEqual(ConnectionStatus.disconnected.rawValue, "Offline")
        XCTAssertEqual(ConnectionStatus.connecting.rawValue, "Connecting...")
        XCTAssertEqual(ConnectionStatus.connected.rawValue, "Connected")
        XCTAssertEqual(ConnectionStatus.error.rawValue, "Error")
    }

    func testLocalizedDescriptionResolves() {
        for status in ConnectionStatus.allCases {
            XCTAssertFalse(status.localizedDescription.isEmpty)
        }
    }
}

final class SliderValueTests: XCTestCase {

    // The thumb is 22pt wide and travels over `width - 22`, so the pointer has to
    // be mapped through the same inset or the thumb lags behind the cursor.
    private let width: CGFloat = 222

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
