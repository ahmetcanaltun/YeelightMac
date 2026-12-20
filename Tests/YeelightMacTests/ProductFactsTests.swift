import XCTest
import YeelightKit
@testable import YeelightMac

/// What a light is called and which picture it gets. None of it is asked of the
/// device, so all of it can be wrong without the device disagreeing.
final class ProductFactsTests: XCTestCase {

    private func device(name: String? = nil, model: String? = nil,
                        host: String = "192.168.1.50") -> YeelightDevice {
        YeelightDevice(id: host, host: host, name: name, model: model)
    }

    // MARK: - Naming

    func testTheNameItsOwnerGaveItWinsOverEverything() {
        let named = device(name: "Desk", model: "lamp15")
        XCTAssertEqual(named.title, "Desk")
    }

    func testAKnownModelIsCalledByItsProductName() {
        XCTAssertEqual(device(model: "lamp15").title, "Monitor Light Bar Pro")
    }

    /// An unknown model is described by its family rather than by a guessed
    /// marketing name, which would read as a fact nobody thinks to check.
    ///
    /// Compared against the family's own word rather than a literal: type names
    /// are translated, and this suite runs in whatever language the Mac is in.
    func testAnUnknownModelIsCalledByItsKind() {
        XCTAssertEqual(device(model: "color4").title, ProductFacts.Family.colourBulb.typeName)
        XCTAssertEqual(device(model: "ceiling10").title, ProductFacts.Family.ceiling.typeName)
    }

    func testADeviceThatSaidNothingIsStillCalledSomething() {
        XCTAssertEqual(device(host: "10.0.0.7").title, "Yeelight 10.0.0.7")
    }

    func testAnEmptyNameIsNotAName() {
        XCTAssertEqual(device(name: "", model: "lamp15").title, "Monitor Light Bar Pro")
    }

    // MARK: - Families

    func testFamiliesComeFromThePrefixOfTheModelName() {
        XCTAssertEqual(ProductFacts.family(of: device(model: "lamp15")), .lightBar)
        XCTAssertEqual(ProductFacts.family(of: device(model: "colore")), .colourBulb)
        XCTAssertEqual(ProductFacts.family(of: device(model: "stripe6")), .lightStrip)
        XCTAssertNil(ProductFacts.family(of: device(model: "somethingelse")))
    }

    /// `desklamp` also starts with neither `lamp` nor anything else useful, so
    /// the longest matching prefix has to win or a desk lamp becomes a light bar.
    func testTheLongestMatchingPrefixWins() {
        XCTAssertEqual(ProductFacts.family(of: device(model: "desklamp")), .deskLamp)
    }

    func testModelNamesAreMatchedRegardlessOfCase() {
        XCTAssertEqual(ProductFacts.family(of: device(model: "LAMP15")), .lightBar)
    }

    func testMonitorLightIconIsLimitedToLamp15RegardlessOfCase() {
        XCTAssertTrue(ProductFacts.usesMonitorLightIcon(for: device(model: "lamp15")))
        XCTAssertTrue(ProductFacts.usesMonitorLightIcon(for: device(model: "LAMP15")))

        for model in ["lamp", "lamp14", "lamp16", "color4", "ceiling10", "desklamp"] {
            XCTAssertFalse(ProductFacts.usesMonitorLightIcon(for: device(model: model)), model)
        }
        XCTAssertFalse(ProductFacts.usesMonitorLightIcon(for: device()))
    }

    // MARK: - Symbols

    /// A symbol name that does not exist on this macOS draws an empty square,
    /// which is the quietest way for a mistake to reach the screen.
    func testEverySymbolThisAppAsksForExists() {
        for family in ProductFacts.Family.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: family.symbol, accessibilityDescription: nil),
                            "\(family.rawValue) asks for \(family.symbol), which this system does not have")
        }
    }

    func testAnUnknownLightStillGetsAPicture() {
        XCTAssertEqual(device(model: "somethingelse").symbolName, "lightbulb.fill")
        XCTAssertEqual(device().symbolName, "lightbulb.fill")
    }
}
