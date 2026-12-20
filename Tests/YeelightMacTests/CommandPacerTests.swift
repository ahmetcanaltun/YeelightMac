import XCTest
@testable import YeelightMac

/// Pacing a slider drag against the device's sixty-commands-a-minute quota.
///
/// Every instant is an offset from one base, so the tests never sleep and never
/// depend on how fast the machine running them is.
final class CommandPacerTests: XCTestCase {

    private let base = ContinuousClock.now

    /// The light's shared budget, passed to every call like the controller does.
    private var budget = CommandBudget()

    private func at(_ ms: Int) -> ContinuousClock.Instant {
        base + .milliseconds(ms)
    }

    private func offer(_ pacer: inout CommandPacer, _ value: Int, _ ms: Int) -> Int? {
        pacer.offer(value, at: at(ms), budget: &budget)
    }

    private func finish(_ pacer: inout CommandPacer, _ ms: Int, with value: Int? = nil) -> Int? {
        pacer.finish(with: value, at: at(ms), budget: &budget)
    }

    func testFirstOfferSendsImmediately() {
        var pacer = CommandPacer()
        XCTAssertEqual(offer(&pacer, 10, 0), 10)
        XCTAssertNil(pacer.nextSendTime(budget: budget), "nothing is left waiting once it went out")
    }

    func testOffersInsideIntervalAreCoalesced() {
        var pacer = CommandPacer()
        XCTAssertEqual(offer(&pacer, 10, 0), 10)
        XCTAssertNil(offer(&pacer, 11, 50))
        XCTAssertNil(offer(&pacer, 12, 100))
        XCTAssertNil(offer(&pacer, 13, 150))
        XCTAssertEqual(pacer.nextSendTime(budget: budget), at(250))
        // Latest wins: the trailing send carries 13, not 11.
        XCTAssertEqual(offer(&pacer, 13, 250), 13)
    }

    func testFinishAlwaysDeliversLatest() {
        var pacer = CommandPacer()
        XCTAssertEqual(offer(&pacer, 10, 0), 10)
        XCTAssertNil(offer(&pacer, 11, 50))
        XCTAssertNil(offer(&pacer, 12, 100))
        XCTAssertNil(offer(&pacer, 13, 150))
        // Well inside the interval, and still delivered: the final value is
        // where the user let go, and losing it leaves the light somewhere else.
        XCTAssertEqual(finish(&pacer, 160), 13)
        XCTAssertNil(pacer.nextSendTime(budget: budget))
    }

    func testFinishSkipsDuplicate() {
        var pacer = CommandPacer()
        XCTAssertEqual(offer(&pacer, 10, 0), 10)
        XCTAssertNil(finish(&pacer, 10))

        // Back to the value already sent before letting go: also nothing to do.
        XCTAssertEqual(offer(&pacer, 20, 1000), 20)
        XCTAssertNil(offer(&pacer, 21, 1050))
        XCTAssertNil(offer(&pacer, 20, 1100))
        XCTAssertNil(finish(&pacer, 1110))
    }

    /// A gesture that ended is forgotten: the same value later is a new request,
    /// because the light may have been changed elsewhere in between.
    func testNewGestureMaySendTheSameValueAgain() {
        var pacer = CommandPacer()
        XCTAssertEqual(offer(&pacer, 10, 0), 10)
        XCTAssertNil(finish(&pacer, 10))
        XCTAssertEqual(offer(&pacer, 10, 5000), 10)
    }

    func testBudgetSlowsLongDrag() {
        var pacer = CommandPacer()
        var sent: [(value: Int, ms: Int)] = []
        var value = 0
        for ms in stride(from: 0, to: 30_000, by: 50) {
            value += 1
            if let out = offer(&pacer, value, ms) { sent.append((out, ms)) }
        }
        let last = 30_000
        if let out = finish(&pacer, last) { sent.append((out, last)) }

        XCTAssertEqual(sent.last?.value, value, "the final value is never lost")
        for (i, first) in sent.enumerated() {
            let inWindow = sent[i...].prefix { $0.ms - first.ms < 60_000 }.count
            XCTAssertLessThanOrEqual(inWindow, 40, "window starting at \(first.ms)ms")
        }
        for (earlier, later) in zip(sent, sent.dropFirst()).dropLast() {
            XCTAssertGreaterThanOrEqual(later.ms - earlier.ms, 250)
        }
    }

    /// A release carries its own value: a key press or a click that was never
    /// part of a drag still lands, and one the light already has does not.
    func testFinishWithValue() {
        var pacer = CommandPacer()
        XCTAssertEqual(finish(&pacer, 0, with: 30), 30)
        XCTAssertEqual(offer(&pacer, 40, 1000), 40)
        XCTAssertNil(finish(&pacer, 1010, with: 40))
    }

    /// Brightness, temperature and ambilight brightness travel over one
    /// connection, so three drags in turn must share one minute's quota rather
    /// than each spending its own.
    func testSharedBudgetAcrossFields() {
        var pacers = [CommandPacer(), CommandPacer(), CommandPacer()]
        var live: [Int] = []
        var value = 0
        for (tick, ms) in stride(from: 0, to: 60_000, by: 20).enumerated() {
            value += 1
            let field = tick % 3
            if offer(&pacers[field], value, ms) != nil { live.append(ms) }
        }
        XCTAssertGreaterThan(live.count, 30, "the budget is meant to be used, not hoarded")
        for (i, first) in live.enumerated() {
            let inWindow = live[i...].prefix { $0 - first < 60_000 }.count
            XCTAssertLessThanOrEqual(inWindow, 40, "window starting at \(first)ms")
        }

        // Every field still ends where it was let go, budget or not, and the
        // releases count: the next drag pays for them.
        budget.prune(at: at(60_000))
        let before = budget.sends.count
        for field in 0..<3 {
            XCTAssertNotNil(finish(&pacers[field], 60_000, with: 1000 + field))
        }
        XCTAssertEqual(budget.sends.count, before + 3)
    }

    /// A held hotkey at the end of the range keeps asking for the same value;
    /// neither the repeats nor the settle that ends them send it again.
    func testStepAtLimitSendsOnce() {
        var pacer = CommandPacer()
        XCTAssertEqual(offer(&pacer, 100, 0), 100)
        for ms in stride(from: 50, to: 2000, by: 50) {
            XCTAssertNil(offer(&pacer, 100, ms))
        }
        XCTAssertNil(finish(&pacer, 2300, with: 100))
    }

    /// While screen matching streams over the connection its frames are
    /// recorded in the same budget, and a final value waits for room under
    /// the connection's cap rather than going out on top of them.
    func testStreamingCapDefersUntilASendAgesOut() {
        // The segment path: one frame every 1200 ms, 50 in a minute.
        for ms in stride(from: 0, to: 60_000, by: 1200) { budget.record(at: at(ms)) }
        XCTAssertNil(budget.nextSlot(within: 55, at: at(59_000)), "room for five more")
        for ms in stride(from: 59_000, to: 59_005, by: 1) { budget.record(at: at(ms)) }
        // 55 in the window: the next fits once the frame at 0 ms ages out.
        XCTAssertEqual(budget.nextSlot(within: 55, at: at(59_010)), at(60_000))
        XCTAssertNil(budget.nextSlot(within: 55, at: at(60_000)))
    }

    func testTransitionMatchesGap() {
        var pacer = CommandPacer()
        XCTAssertEqual(pacer.transitionMs(at: at(0)), 500, "nothing sent yet")
        XCTAssertEqual(offer(&pacer, 10, 0), 10)
        XCTAssertEqual(pacer.transitionMs(at: at(300)), 300)
        XCTAssertEqual(pacer.transitionMs(at: at(10)), 30)
        XCTAssertEqual(pacer.transitionMs(at: at(2000)), 1000, "capped at a second")
    }

    /// Two sliders dragged at once still leave a second between sends on the
    /// connection — the rate a `lamp15` was seen to survive over TCP.
    func testMinGapSpacesLiveSendsAcrossFields() {
        budget = CommandBudget(minGap: .seconds(1))
        var brightness = CommandPacer()
        var temperature = CommandPacer()
        XCTAssertEqual(offer(&brightness, 10, 0), 10)
        XCTAssertNil(offer(&temperature, 3000, 300), "another field inside the gap waits")
        XCTAssertEqual(temperature.nextSendTime(budget: budget), at(1000))
        XCTAssertNil(offer(&brightness, 11, 600), "its own interval passed, the connection's gap did not")
        XCTAssertEqual(offer(&temperature, 3100, 1000), 3100)
        XCTAssertEqual(finish(&brightness, 1100), 11, "a release is never held back by the gap")
    }
}
