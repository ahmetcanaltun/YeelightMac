import XCTest
@testable import YeelightMac

/// A light that is unplugged gets asked again and again, so the gaps have to
/// grow — and stop growing, or a lamp plugged back in an hour later would be
/// noticed an hour after that.
final class RetryScheduleTests: XCTestCase {

    func testDelaysBackOffAndCap() {
        var schedule = RetrySchedule()
        let delays = (0..<7).map { _ in schedule.next() }
        XCTAssertEqual(delays, [.seconds(2), .seconds(4), .seconds(8), .seconds(16),
                                .seconds(30), .seconds(30), .seconds(30)])
    }

    func testResetStartsOver() {
        var schedule = RetrySchedule()
        _ = schedule.next()
        _ = schedule.next()
        _ = schedule.next()
        schedule.reset()
        XCTAssertEqual(schedule.next(), .seconds(2))
        XCTAssertEqual(schedule.next(), .seconds(4))
    }
}
