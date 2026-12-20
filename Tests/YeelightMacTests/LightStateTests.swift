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

    // MARK: - Grabbing the thumb rather than pointing at the track

    func testThumbCentreIsTheInverseOfTheValueMapping() {
        for value in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let centre = sliderThumbCenter(for: value, width: width)
            XCTAssertEqual(sliderValue(at: centre, width: width), value, accuracy: 0.0001)
        }
    }

    func testPressOnTheThumbKeepsItsOffset() {
        // Thumb at 0.5 has its centre at 111 and its edges at 100 and 122.
        // Pressing near an edge must report how far from centre that was, so the
        // drag can subtract it and leave the colour where it is.
        XCTAssertEqual(sliderGrabOffset(pressedAt: 101, value: 0.5, width: width) ?? .nan,
                       -10, accuracy: 0.0001)
        XCTAssertEqual(sliderGrabOffset(pressedAt: 121, value: 0.5, width: width) ?? .nan,
                       10, accuracy: 0.0001)
        XCTAssertEqual(sliderGrabOffset(pressedAt: 111, value: 0.5, width: width) ?? .nan,
                       0, accuracy: 0.0001)
    }

    func testPressOnTheTrackIsNotAGrab() {
        // Outside the thumb means "put it here", which still jumps.
        XCTAssertNil(sliderGrabOffset(pressedAt: 40, value: 0.5, width: width))
        XCTAssertNil(sliderGrabOffset(pressedAt: 200, value: 0.5, width: width))
    }

    func testGrabbingTheEdgeOfTheThumbDoesNotMoveTheValue() {
        // The bug this exists for: press 10pt left of centre, do not move, and
        // the value must be exactly what it was rather than sliding under the
        // pointer.
        let value = 0.5
        let press = sliderThumbCenter(for: value, width: width) - 10
        let offset = sliderGrabOffset(pressedAt: press, value: value, width: width) ?? 0
        XCTAssertEqual(sliderValue(at: press - offset, width: width), value, accuracy: 0.0001)
    }

    // MARK: - Protecting a value the user just set

    func testHeldFieldIgnoresTheDevicesOlderValue() {
        // The device publishes its whole accumulated state on every
        // notification, so one sent for an unrelated property carries the stale
        // power value. Without the hold, a freshly flipped switch snaps back.
        var state = LightState()
        state.isOn = true

        let stale = YeelightState(properties: ["power": "off", "bright": "40"])
        let merged = state.merging(stale, ignoringSliders: false, holding: [.isOn])

        XCTAssertTrue(merged.isOn, "the switch the user just flipped must survive")
        XCTAssertEqual(merged.brightness, 40, "unheld fields still follow the device")
    }

    func testUnheldFieldsStillFollowTheDevice() {
        var state = LightState()
        state.isOn = true

        let update = YeelightState(properties: ["power": "off"])
        let merged = state.merging(update, ignoringSliders: false)

        XCTAssertFalse(merged.isOn, "with nothing held the device wins")
    }

    func testHoldingOneFieldDoesNotFreezeTheOthers() {
        var state = LightState()
        state.brightness = 90

        let update = YeelightState(properties: [
            "bright": "10", "ct": "3000", "bg_bright": "55"
        ])
        let merged = state.merging(update, ignoringSliders: false, holding: [.brightness])

        XCTAssertEqual(merged.brightness, 90)
        XCTAssertEqual(merged.colorTemperature, 3000)
        XCTAssertEqual(merged.backgroundBrightness, 55)
    }
}


// MARK: - The popover's favourites

@MainActor
final class PanelLayoutTests: XCTestCase {

    /// A domain of its own, so these do not read or overwrite the favourites of
    /// whoever is running the tests.
    private func freshDefaults(_ name: String = #function) -> UserDefaults {
        let suite = "PanelLayoutTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    private func titles(_ favourites: [Favourite]) -> [String] {
        favourites.map {
            switch $0 {
            case .preset(let preset): preset.id
            case .deviceEffect(let effect): "effect.\(effect.rawValue)"
            case .livePattern(let pattern): "pattern.\(pattern.rawValue)"
            }
        }
    }

    func testAFreshInstallOffersTheApprovedRow() {
        let layout = PanelLayout(defaults: freshDefaults())
        let row = layout.favourites(presets: Preset.all, deviceEffects: true, livePatterns: true)
        XCTAssertEqual(titles(row), ["work", "reading", "cozy", "effect.rainbow"])
    }

    func testALightWithoutColourIsNeverOfferedAnEffect() {
        let layout = PanelLayout(defaults: freshDefaults())
        let row = layout.favourites(presets: Preset.all, deviceEffects: false, livePatterns: false)
        XCTAssertEqual(titles(row), ["work", "reading", "cozy"])
    }

    func testTheRowStopsAtFour() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.preset(Preset.all[2]))                  // star Gaming
        layout.toggle(.livePattern(.comet))                     // and a pattern
        let row = layout.favourites(presets: Preset.all, deviceEffects: true, livePatterns: true)
        XCTAssertEqual(row.count, PanelLayout.favouriteSlots)
        XCTAssertEqual(titles(row), ["work", "reading", "gaming", "cozy"],
                       "scenes come first, so a starred pattern waits for a free slot")
    }

    func testUnstarringMakesRoomInOrder() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.preset(Preset.all[0]))                  // unstar Work
        layout.toggle(.livePattern(.plasma))
        let row = layout.favourites(presets: Preset.all, deviceEffects: true, livePatterns: true)
        XCTAssertEqual(titles(row), ["reading", "cozy", "effect.rainbow", "pattern.plasma"])
    }

    func testASavedSceneIsACandidateWithoutBeingStarred() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.preset(Preset.all[0]))
        let saved = Preset.capturing(LightState(), segmentCount: nil, name: "Mine")
        let row = layout.favourites(presets: Preset.all + [saved],
                                    deviceEffects: false, livePatterns: false)
        XCTAssertEqual(titles(row), ["reading", "cozy", saved.id])
    }

    func testAnArrangementSurvivesARelaunch() {
        // "Never arranged" falls back to the defaults, but "arranged to offer
        // everything" is an empty set and must not be mistaken for the same.
        let defaults = freshDefaults()
        let first = PanelLayout(defaults: defaults)
        for id in first.hidden { first.toggle(element(id)) }
        XCTAssertTrue(first.hidden.isEmpty)

        let second = PanelLayout(defaults: defaults)
        XCTAssertTrue(second.hidden.isEmpty)
        XCTAssertTrue(second.isFavourite(.livePattern(.fire)))
    }

    private func element(_ id: String) -> PanelElement {
        let all = Preset.all.map(PanelElement.preset)
            + DeviceEffect.allCases.map(PanelElement.deviceEffect)
            + SegmentEffect.Pattern.allCases.map(PanelElement.livePattern)
        return all.first { $0.id == id }!
    }

    func testEffectIdentifiersDoNotCollide() {
        let ids = DeviceEffect.allCases.map { PanelElement.deviceEffect($0).id }
            + SegmentEffect.Pattern.allCases.map { PanelElement.livePattern($0).id }
            + Preset.all.map { PanelElement.preset($0).id }
        XCTAssertEqual(Set(ids).count, ids.count)
        // The two effect families share several names — fire, ocean, police —
        // so the prefixes keep a colour flow from being unstarred by the live
        // pattern of the same name.
        XCTAssertNotEqual(PanelElement.deviceEffect(.police).id,
                          PanelElement.livePattern(.alternate).id)
    }
}

// MARK: - Which favourite is lit

final class PresetMatchTests: XCTestCase {

    private func state(on: Bool = true, brightness: Int, kelvin: Int,
                       background: Bool = false, backgroundBrightness: Int = 50,
                       backgroundRGB: Int? = nil) -> LightState {
        var state = LightState()
        state.isOn = on
        state.brightness = brightness
        state.colorTemperature = kelvin
        state.backgroundIsOn = background
        state.backgroundBrightness = backgroundBrightness
        state.backgroundRGB = backgroundRGB
        return state
    }

    private var work: Preset { Preset.all.first { $0.id == "work" }! }
    private var cozy: Preset { Preset.all.first { $0.id == "cozy" }! }

    func testALightShowingThePresetMatchesIt() {
        XCTAssertTrue(work.matches(state(brightness: 100, kelvin: 5000), hasBackground: true))
    }

    func testMovingAnythingItSetsBreaksTheMatch() {
        XCTAssertFalse(work.matches(state(brightness: 99, kelvin: 5000), hasBackground: true))
        XCTAssertFalse(work.matches(state(brightness: 100, kelvin: 4000), hasBackground: true))
        XCTAssertFalse(work.matches(state(on: false, brightness: 100, kelvin: 5000),
                                    hasBackground: true))
        // Work switches the ambilight off, so a lit one is not Work.
        XCTAssertFalse(work.matches(state(brightness: 100, kelvin: 5000, background: true),
                                    hasBackground: true))
    }

    func testTheBackgroundHalfOnlyCountsWhereThereIsOne() {
        let bulb = state(brightness: 30, kelvin: 2700)
        XCTAssertFalse(cozy.matches(bulb, hasBackground: true))
        XCTAssertTrue(cozy.matches(bulb, hasBackground: false))
        XCTAssertTrue(cozy.matches(state(brightness: 30, kelvin: 2700, background: true,
                                         backgroundBrightness: 30, backgroundRGB: 0xFF4500),
                                   hasBackground: true))
    }

    // MARK: A bulb's own colour

    private func bulb(rgb: Int, showsColor: Bool, brightness: Int = 70) -> LightState {
        var state = LightState()
        state.isOn = true
        state.brightness = brightness
        state.colorTemperature = 4000
        state.rgb = rgb
        state.mainShowsColor = showsColor
        return state
    }

    func testCapturingABulbInColourModeKeepsTheColour() {
        let preset = Preset.capturing(bulb(rgb: 0xFF0000, showsColor: true),
                                      segmentCount: nil, name: "Red")
        XCTAssertEqual(preset.main, .color(rgb: 0xFF0000, brightness: 70))
        XCTAssertTrue(preset.matches(bulb(rgb: 0xFF0000, showsColor: true), hasBackground: false))
    }

    func testCapturingABulbInWhiteKeepsTheTemperature() {
        let preset = Preset.capturing(bulb(rgb: 0xFF0000, showsColor: false),
                                      segmentCount: nil, name: "White")
        XCTAssertEqual(preset.main, .colorTemperature(kelvin: 4000, brightness: 70))
    }

    func testColourAndWhiteDoNotMatchEachOther() {
        let red = Preset.capturing(bulb(rgb: 0xFF0000, showsColor: true),
                                   segmentCount: nil, name: "Red")
        // The same bulb, switched to white: its last colour is still reported
        // but it is not what is showing.
        XCTAssertFalse(red.matches(bulb(rgb: 0xFF0000, showsColor: false), hasBackground: false))
        XCTAssertFalse(red.matches(bulb(rgb: 0x00FF00, showsColor: true), hasBackground: false))

        let reading = Preset.all.first { $0.id == "reading" }!
        var colourBulb = bulb(rgb: 0xFF0000, showsColor: true, brightness: 60)
        XCTAssertFalse(reading.matches(colourBulb, hasBackground: false))
        colourBulb.mainShowsColor = false
        XCTAssertTrue(reading.matches(colourBulb, hasBackground: false))
    }

    func testTheReportedColourModeIsMerged() {
        let colour = LightState().merging(YeelightState(properties: ["color_mode": "1"]),
                                          ignoringSliders: false)
        XCTAssertTrue(colour.mainShowsColor)
        let white = colour.merging(YeelightState(properties: ["color_mode": "2"]),
                                   ignoringSliders: false)
        XCTAssertFalse(white.mainShowsColor)
        // Not reported: unchanged, rather than assumed white.
        XCTAssertTrue(colour.merging(YeelightState(properties: [:]), ignoringSliders: false)
            .mainShowsColor)
    }

    // MARK: Names and storage

    func testOnlyBuiltInNamesAreLookedUp() {
        let saved = Preset.capturing(LightState(), segmentCount: nil, name: "Work")
        XCTAssertFalse(saved.isBuiltIn)
        XCTAssertTrue(Preset.all.allSatisfy(\.isBuiltIn))
    }

    func testAPresetSavedWithAnIconStillLoads() throws {
        // Earlier versions stored an `icon` nothing draws any more.
        let preset = Preset.capturing(LightState(), segmentCount: nil, name: "Old")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as! [String: Any]
        json["icon"] = "star"
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(Preset.self, from: data)
        XCTAssertEqual(decoded, preset)
    }
}
