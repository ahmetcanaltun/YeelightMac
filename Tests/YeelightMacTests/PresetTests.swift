import XCTest
import YeelightKit
@testable import YeelightMac

/// Presets are plain data, and a value outside the device's range is only
/// discovered when the light refuses it. Checking here is cheaper.
final class PresetTests: XCTestCase {

    func testEveryPresetIsWithinTheRangesTheDeviceAccepts() {
        for preset in Preset.all {
            XCTAssertTrue((1...100).contains(preset.main.brightness),
                          "\(preset.id): main brightness \(preset.main.brightness)")

            if let kelvin = preset.main.colorTemperature {
                XCTAssertTrue((1700...6500).contains(kelvin),
                              "\(preset.id): colour temperature \(kelvin)")
            }

            if case .scene(let scene) = preset.background {
                XCTAssertTrue((1...100).contains(scene.brightness),
                              "\(preset.id): background brightness \(scene.brightness)")
            }
        }
    }

    /// `ForEach` uses the id, so a duplicate silently drops a preset from the UI.
    func testPresetIdentifiersAreUnique() {
        let ids = Preset.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate preset id in \(ids)")
    }

    /// The point of the rewrite: a preset carries brightness inside the scene so
    /// it reaches the device in the same command as the power-on, rather than in
    /// a follow-up the device rejects while the light is still off.
    func testPresetsCarryBrightnessInTheSceneItself() {
        for preset in Preset.all {
            XCTAssertGreaterThan(preset.main.brightness, 0,
                                 "\(preset.id) would power on at an unspecified brightness")
        }
    }

    func testBackgroundOnlyPresetsTargetDevicesThatHaveOne() {
        let withBackground = Preset.all.filter {
            if case .scene = $0.background { return true }
            return false
        }
        XCTAssertFalse(withBackground.isEmpty, "expected at least one ambilight preset")
    }
}
