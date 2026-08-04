import XCTest
import YeelightKit
@testable import YeelightMac

/// Which controls a device is offered. Getting this wrong is invisible in the
/// worst way: the light answers `ok`-shaped nothing, or refuses a method that
/// was never in its list, and the app looks broken rather than mismatched.
@MainActor
final class CapabilityTests: XCTestCase {

    private func controller(support: Set<String>) -> LightController {
        LightController(device: YeelightDevice(id: "test", host: "127.0.0.1",
                                               model: "test", support: support))
    }

    /// The Monitor Light Bar: brightness and colour temperature on the main
    /// channel, colour only on the ambilight.
    func testAColourTemperatureLightIsNotOfferedColour() {
        let light = controller(support: ["set_power", "set_bright", "set_ct_abx",
                                         "bg_set_power", "bg_set_rgb"])
        XCTAssertTrue(light.mainSupportsBrightness)
        XCTAssertTrue(light.mainSupportsColorTemperature)
        XCTAssertFalse(light.mainSupportsColor)
        XCTAssertTrue(light.hasBackgroundLight)
    }

    /// The colour bulb: colour on its own channel, and no ambilight at all —
    /// which is why its colour control cannot live in that section.
    func testAColourBulbIsOfferedColourOnItsOwnChannel() {
        let bulb = controller(support: ["set_power", "set_bright", "set_ct_abx",
                                        "set_rgb", "set_hsv"])
        XCTAssertTrue(bulb.mainSupportsColor)
        XCTAssertFalse(bulb.hasBackgroundLight)
    }

    /// A hand-entered device advertises nothing, and nothing means unknown
    /// rather than absent — ruling controls out would leave it unusable.
    func testADeviceThatAdvertisedNothingIsOfferedEverything() {
        let unknown = controller(support: [])
        XCTAssertTrue(unknown.mainSupportsBrightness)
        XCTAssertTrue(unknown.mainSupportsColorTemperature)
        XCTAssertTrue(unknown.mainSupportsColor)
        XCTAssertTrue(unknown.hasBackgroundLight)
    }

    /// The protocol takes degrees and per cent; the picker works in fractions.
    /// The far right of a hue slider is 360 degrees, which the device rejects —
    /// the range is 0...359 and 360 is the same colour as 0.
    func testThePickerIsTranslatedIntoTheUnitsTheProtocolAccepts() {
        XCTAssertEqual(LightController.degrees(hue: 0, saturation: 0).hue, 0)
        XCTAssertEqual(LightController.degrees(hue: 1, saturation: 1).hue, 0)
        XCTAssertEqual(LightController.degrees(hue: 0.5, saturation: 1).hue, 180)
        XCTAssertEqual(LightController.degrees(hue: 0, saturation: 1).saturation, 100)
        XCTAssertEqual(LightController.degrees(hue: 0, saturation: 0.5).saturation, 50)

        // Whatever a slider hands over, the device has to accept it.
        for step in 0...100 {
            let value = Double(step) / 100
            let (hue, saturation) = LightController.degrees(hue: value, saturation: value)
            XCTAssertTrue((0...359).contains(hue), "hue \(hue)")
            XCTAssertTrue((0...100).contains(saturation), "saturation \(saturation)")
        }
    }

    /// Sections cannot be inferred from anything the device says, so a light
    /// that advertises the method but has never been counted gets no section
    /// controls: an array of the wrong length is accepted silently.
    func testSectionsNeedMoreThanTheMethodBeingAdvertised() {
        let uncounted = controller(support: ["set_power", "set_segment_rgb"])
        XCTAssertNil(uncounted.segmentCount)
    }
}
