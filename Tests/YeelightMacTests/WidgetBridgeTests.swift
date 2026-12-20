import XCTest
@testable import YeelightMac

final class WidgetBridgeTests: XCTestCase {

    private let deviceID = "device-123"

    private func snapshot(isOn: Bool = true,
                          brightness: Int = 50,
                          isConnected: Bool = true,
                          supportsBrightness: Bool = true) -> WidgetBridge.Snapshot {
        WidgetBridge.Snapshot(isOn: isOn,
                              brightness: brightness,
                              deviceName: "Test light",
                              isConnected: isConnected,
                              deviceID: deviceID,
                              supportsBrightness: supportsBrightness)
    }

    func testToggleRequiresConnectedMatchingDeviceAndNonemptyTarget() {
        let current = snapshot()

        XCTAssertTrue(current.allows(.toggle, target: deviceID))
        XCTAssertFalse(current.allows(.toggle, target: "another-device"))
        XCTAssertFalse(current.allows(.toggle, target: ""))
    }

    func testBrightnessActionsRequireLightOnAndBrightnessSupport() {
        let current = snapshot()

        XCTAssertTrue(current.allows(.brighter, target: deviceID))
        XCTAssertTrue(current.allows(.dimmer, target: deviceID))
        XCTAssertFalse(snapshot(isOn: false).allows(.brighter, target: deviceID))
        XCTAssertFalse(snapshot(isOn: false).allows(.dimmer, target: deviceID))
        XCTAssertFalse(snapshot(supportsBrightness: false).allows(.brighter, target: deviceID))
        XCTAssertFalse(snapshot(supportsBrightness: false).allows(.dimmer, target: deviceID))
    }

    func testBrightnessActionsRespectMinimumAndMaximum() {
        XCTAssertFalse(snapshot(brightness: 100).allows(.brighter, target: deviceID))
        XCTAssertTrue(snapshot(brightness: 100).allows(.dimmer, target: deviceID))
        XCTAssertTrue(snapshot(brightness: 1).allows(.brighter, target: deviceID))
        XCTAssertFalse(snapshot(brightness: 1).allows(.dimmer, target: deviceID))
    }

    func testOfflineOrMismatchedTargetRejectsEveryAction() {
        let actions: [WidgetBridge.Action] = [.toggle, .brighter, .dimmer]

        for action in actions {
            XCTAssertFalse(snapshot(isConnected: false).allows(action, target: deviceID), "offline: \(action)")
            XCTAssertFalse(snapshot().allows(action, target: "wrong-device"), "wrong target: \(action)")
            XCTAssertFalse(snapshot().allows(action, target: ""), "empty target: \(action)")
        }
    }
}
