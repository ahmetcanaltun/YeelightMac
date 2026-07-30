import XCTest
@testable import YeelightMac

/// The colour pipeline behind screen matching. Pure arithmetic, so it is tested
/// here rather than by pointing a light at a screen.
final class ScreenColorMathTests: XCTestCase {

    private func linear(_ byte: Int) -> Double { ScreenColorMath.linearFromByte[byte] }

    private func channels(_ packed: Int) -> (r: Int, g: Int, b: Int) {
        ((packed >> 16) & 0xFF, (packed >> 8) & 0xFF, packed & 0xFF)
    }

    /// The reason averaging happens in linear light at all: half a black screen
    /// and half a white one is perceptually far brighter than 50% grey. Averaging
    /// the gamma-encoded bytes would land on 128 and look muddy.
    func testHalfBlackHalfWhiteAveragesWellAboveMidGrey() {
        let mean = (r: 0.5, g: 0.5, b: 0.5)   // linear
        let (red, green, blue) = channels(ScreenColorMath.pack(mean))

        XCTAssertEqual(red, green)
        XCTAssertEqual(green, blue)
        XCTAssertGreaterThan(red, 180, "linear 0.5 should encode to roughly 188, not 128")
        XCTAssertLessThan(red, 200)
    }

    func testGreyStaysGreyRatherThanPickingUpAHue() {
        let (red, green, blue) = channels(ScreenColorMath.pack((r: 0.2, g: 0.2, b: 0.2)))
        XCTAssertEqual(red, green)
        XCTAssertEqual(green, blue)
    }

    /// A saturated screen must stay recognisably that colour.
    func testARedScreenStaysRed() {
        let (red, green, blue) = channels(ScreenColorMath.pack((r: linear(255), g: 0, b: 0)))
        XCTAssertEqual(red, 255)
        XCTAssertEqual(green, 0)
        XCTAssertEqual(blue, 0)
    }

    /// The boost should make a washed-out average more colourful without
    /// changing which colour it is or how bright it reads.
    func testBoostIncreasesPurityButKeepsThePeakChannel() {
        let mean = (r: linear(200), g: linear(160), b: linear(160))
        let (red, green, blue) = channels(ScreenColorMath.pack(mean))

        XCTAssertEqual(red, 200, "the brightest channel anchors the result")
        XCTAssertEqual(green, blue, "a neutral pair must stay neutral")
        XCTAssertLessThan(green, 160, "the gap to the peak should have widened")
        XCTAssertGreaterThan(green, 0)
    }

    /// Yeelight treats 0x000000 as "off" rather than as a colour, so a dark
    /// screen has to floor somewhere above black.
    func testABlackScreenDimsRatherThanSwitchingTheLightOff() {
        let packed = ScreenColorMath.pack((r: 0, g: 0, b: 0))
        XCTAssertEqual(packed, 0, "an exactly black mean has no hue to preserve")

        // Anything with the faintest signal must survive as a visible colour.
        let nearlyBlack = ScreenColorMath.pack((r: 0.0001, g: 0, b: 0))
        XCTAssertGreaterThan((nearlyBlack >> 16) & 0xFF, 0)
    }

    func testEncodeIsTheInverseOfTheLinearTable() {
        for byte in stride(from: 0, through: 255, by: 15) {
            let roundTripped = ScreenColorMath.byte(ScreenColorMath.encode(linear(byte)))
            XCTAssertEqual(roundTripped, byte, accuracy: 1)
        }
    }
}
