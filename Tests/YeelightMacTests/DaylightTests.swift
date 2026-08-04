import XCTest
@testable import YeelightMac

/// The daylight ramp is a pure function of the clock, which is the only reason
/// it can be checked at all: the alternative is waiting until evening.
final class DaylightTests: XCTestCase {

    /// A fixed calendar, so a machine in another zone gets the same answers.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 8, day: 5,
                                           hour: hour, minute: minute))!
    }

    private let schedule = DaylightSchedule(dayHour: 12, nightHour: 22,
                                            dayKelvin: 5000, nightKelvin: 2700)

    func testTheAnchorHoursGiveTheirOwnTemperatures() {
        XCTAssertEqual(schedule.kelvin(at: at(12), calendar: calendar), 5000)
        XCTAssertEqual(schedule.kelvin(at: at(22), calendar: calendar), 2700)
    }

    func testTheAfternoonIsBetweenTheTwo() {
        let afternoon = schedule.kelvin(at: at(17), calendar: calendar)
        XCTAssertTrue((2700...5000).contains(afternoon), "\(afternoon) K")
        XCTAssertNotEqual(afternoon, 5000)
        XCTAssertNotEqual(afternoon, 2700)
    }

    /// Warming through the evening, cooling through the morning. Checked as a
    /// direction rather than as values, which is what a ramp actually promises.
    func testItOnlyWarmsBetweenDayAndNight() {
        var previous = Int.max
        for hour in 12...22 {
            let kelvin = schedule.kelvin(at: at(hour), calendar: calendar)
            XCTAssertLessThanOrEqual(kelvin, previous, "warmed then cooled at \(hour):00")
            previous = kelvin
        }
    }

    func testItOnlyCoolsBetweenNightAndDay() {
        var previous = Int.min
        for hour in [22, 23, 0, 1, 6, 9, 11, 12] {
            let kelvin = schedule.kelvin(at: at(hour), calendar: calendar)
            XCTAssertGreaterThanOrEqual(kelvin, previous, "cooled then warmed at \(hour):00")
            previous = kelvin
        }
    }

    /// The night-to-day half of the ramp crosses midnight, which is where an
    /// implementation that subtracts hours goes backwards through the day.
    func testTheRampCrossesMidnightWithoutJumping() {
        let before = schedule.kelvin(at: at(23, 59), calendar: calendar)
        let after = schedule.kelvin(at: at(0, 1), calendar: calendar)
        XCTAssertLessThan(abs(after - before), 100, "\(before) K jumped to \(after) K")
    }

    /// Someone who works nights sets the hours the other way round, and the
    /// schedule has no opinion about which is "day".
    func testAnInvertedScheduleWorksTheSameWay() {
        let nights = DaylightSchedule(dayHour: 2, nightHour: 14,
                                      dayKelvin: 5000, nightKelvin: 2700)
        XCTAssertEqual(nights.kelvin(at: at(2), calendar: calendar), 5000)
        XCTAssertEqual(nights.kelvin(at: at(14), calendar: calendar), 2700)
        let between = nights.kelvin(at: at(8), calendar: calendar)
        XCTAssertTrue((2700...5000).contains(between), "\(between) K")
    }

    func testBothAnchorsAtTheSameHourIsNotADivisionByZero() {
        let flat = DaylightSchedule(dayHour: 9, nightHour: 9,
                                    dayKelvin: 4000, nightKelvin: 2700)
        XCTAssertEqual(flat.kelvin(at: at(3), calendar: calendar), 4000)
        XCTAssertEqual(flat.kelvin(at: at(15), calendar: calendar), 4000)
    }

    /// The light rejects anything outside its own range, so the schedule can
    /// never hand one out however it is configured.
    func testTemperaturesStayInsideWhatTheDeviceAccepts() {
        let extreme = DaylightSchedule(dayHour: 12, nightHour: 22,
                                       dayKelvin: 99000, nightKelvin: 100)
        for hour in 0..<24 {
            let kelvin = extreme.kelvin(at: at(hour), calendar: calendar)
            XCTAssertTrue(DaylightSchedule.kelvinRange.contains(kelvin),
                          "\(kelvin) K at \(hour):00 is outside the device's range")
        }
    }
}
