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


// MARK: - Arranging the panel

@MainActor
final class PanelLayoutTests: XCTestCase {

    /// A domain of its own, so these do not read or overwrite the arrangement of
    /// whoever is running the tests.
    private func freshDefaults(_ name: String = #function) -> UserDefaults {
        let suite = "PanelLayoutTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    func testSleepTimerStartsHiddenOnAFreshInstall() {
        let layout = PanelLayout(defaults: freshDefaults())
        XCTAssertTrue(layout.isHidden(.sleepTimer))
        XCTAssertFalse(layout.isHidden(.presets))
    }

    func testTurningTheSleepTimerOnSurvivesARelaunch() {
        // The distinction this exists for: "never arranged" has to fall back to
        // the defaults, but "arranged to show everything" is an empty set and
        // must not be mistaken for the same thing.
        let defaults = freshDefaults()
        let first = PanelLayout(defaults: defaults)
        first.toggle(.sleepTimer)
        XCTAssertTrue(first.isShowingEverything)

        let second = PanelLayout(defaults: defaults)
        XCTAssertFalse(second.isHidden(.sleepTimer))
        XCTAssertTrue(second.isShowingEverything)
    }

    func testHidingAndShowingAPartOfASection() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.mainTemperaturePresets)
        XCTAssertTrue(layout.isHidden(.mainTemperaturePresets))
        // The section it lives in is untouched.
        XCTAssertFalse(layout.isHidden(.mainLight))

        layout.toggle(.mainTemperaturePresets)
        XCTAssertFalse(layout.isHidden(.mainTemperaturePresets))
    }

    func testShowEverythingClearsTheDefaultsToo() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.presets)
        layout.showEverything()
        XCTAssertTrue(layout.isShowingEverything)
        XCTAssertFalse(layout.isHidden(.sleepTimer))
    }

    func testEveryControlSectionHasAnElement() {
        // The switch in the extension is exhaustive, so this is really checking
        // that no two sections were given the same element by a copy-paste.
        let elements = ControlSection.allCases.map(\.element.id)
        XCTAssertEqual(Set(elements).count, ControlSection.allCases.count)
    }

    func testEffectIdentifiersDoNotCollide() {
        let ids = DeviceEffect.allCases.map { PanelElement.deviceEffect($0).id }
            + SegmentEffect.Pattern.allCases.map { PanelElement.livePattern($0).id }
        XCTAssertEqual(Set(ids).count, ids.count)
        // The two families share several names — fire, ocean, police — so the
        // prefixes are what keeps a colour flow from being turned off by hiding
        // the live pattern of the same name.
        XCTAssertNotEqual(PanelElement.deviceEffect(.police).id,
                          PanelElement.livePattern(.alternate).id)
    }

    // MARK: - The two surfaces

    func testTheWindowIgnoresTheArrangement() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.presets)
        XCTAssertFalse(layout.shows(.presets, on: .popover))
        XCTAssertTrue(layout.shows(.presets, on: .window),
                      "the window is the copy with room and shows everything")
    }

    func testArrangingKeepsHiddenThingsOnScreenToBeSwitchedBackOn() {
        let layout = PanelLayout(defaults: freshDefaults())
        layout.toggle(.presets)
        layout.isEditing = true
        XCTAssertTrue(layout.shows(.presets, on: .popover))
        XCTAssertTrue(layout.isHidden(.presets), "still off, just still reachable")
    }
}
