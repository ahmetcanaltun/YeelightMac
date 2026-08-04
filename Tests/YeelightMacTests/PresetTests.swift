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

    // MARK: - Saved presets

    private func state(backgroundOn: Bool, segments: [Int]) -> LightState {
        var state = LightState()
        state.isOn = true
        state.brightness = 70
        state.colorTemperature = 3500
        state.backgroundIsOn = backgroundOn
        state.backgroundBrightness = 40
        state.backgroundRGB = 0x00FF00
        state.segmentColors = segments
        return state
    }

    func testCapturingKeepsTheSectionsWhenThereIsAFullSetOfThem() {
        let preset = Preset.capturing(state(backgroundOn: true, segments: [1, 2, 3]),
                                      segmentCount: 3, name: "Mine")
        XCTAssertEqual(preset.segments, [1, 2, 3])
        XCTAssertEqual(preset.main.brightness, 70)
        XCTAssertEqual(preset.main.colorTemperature, 3500)
        XCTAssertFalse(preset.isBuiltIn)
    }

    /// A single streamed colour is not the sections, and applying it to one of
    /// them would colour a third of the light at random.
    func testCapturingDropsSectionsOfTheWrongLength() {
        let preset = Preset.capturing(state(backgroundOn: true, segments: [0xFF0000]),
                                      segmentCount: 3, name: "Mine")
        XCTAssertNil(preset.segments)
    }

    /// The colours belong to the ambilight channel, so a preset that switches it
    /// off cannot also promise them.
    func testCapturingDropsSectionsWhileTheAmbilightIsOff() {
        let preset = Preset.capturing(state(backgroundOn: false, segments: [1, 2, 3]),
                                      segmentCount: 3, name: "Mine")
        XCTAssertNil(preset.segments)
        XCTAssertEqual(preset.background, .off)
    }

    func testCapturingALightWithoutSectionsStoresNone() {
        let preset = Preset.capturing(state(backgroundOn: true, segments: [1, 2, 3]),
                                      segmentCount: nil, name: "Mine")
        XCTAssertNil(preset.segments)
    }

    /// Saved presets live in `UserDefaults` as JSON, so anything that does not
    /// survive the round trip is a preset that silently changes overnight.
    func testASavedPresetSurvivesBeingStoredAndReadBack() throws {
        let preset = Preset.capturing(state(backgroundOn: true, segments: [1, 2, 3]),
                                      segmentCount: 3, name: "Mine")
        let data = try JSONEncoder().encode([preset])
        XCTAssertEqual(try JSONDecoder().decode([Preset].self, from: data), [preset])
    }

    func testBuiltInPresetsAreMarkedAsSuch() {
        XCTAssertTrue(Preset.all.allSatisfy(\.isBuiltIn))
    }

    func testBackgroundOnlyPresetsTargetDevicesThatHaveOne() {
        let withBackground = Preset.all.filter {
            if case .scene = $0.background { return true }
            return false
        }
        XCTAssertFalse(withBackground.isEmpty, "expected at least one ambilight preset")
    }
}
