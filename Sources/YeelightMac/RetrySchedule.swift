//
//  RetrySchedule.swift
//  YeelightMac
//

import Foundation

/// How long to wait before asking an unreachable light again.
///
/// The gaps grow because every attempt is a TCP connect against a device that
/// accepts four at once, and one that is half-awake can be wedged by being
/// hammered. They stop growing at thirty seconds because the usual reason a
/// light does not answer is that it is unplugged, and one plugged back in
/// should be picked up while the person is still standing next to it.
struct RetrySchedule {
    static let delays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)]

    private var attempt = 0

    /// The wait before the next attempt. Past the end of the list the last
    /// delay repeats for as long as the light stays away.
    mutating func next() -> Duration {
        let delay = Self.delays[min(attempt, Self.delays.count - 1)]
        attempt += 1
        return delay
    }

    /// Back to the shortest wait, for when the light has been reached.
    mutating func reset() {
        attempt = 0
    }
}
