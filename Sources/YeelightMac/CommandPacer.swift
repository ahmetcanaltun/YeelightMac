//
//  CommandPacer.swift
//  YeelightMac
//

import Foundation

/// How many slider values one connection may send in a rolling minute, shared
/// by every slider of one light.
///
/// The device's quota is sixty commands a minute *per connection*, and on a
/// `lamp15` the main brightness, the main temperature and the ambilight
/// brightness all travel over the same one. A budget per field would let three
/// drags in a row spend nearly three times the quota, after which the device
/// silently drops everything. So the fields share this one, and it sits well
/// below sixty because the same connection also carries state reads, power
/// toggles and the releases that end each drag.
///
/// Pure: instants are passed in, so it can be tested without waiting.
struct CommandBudget {

    let limit: Int
    let window: Duration
    /// Slots a drag may not take, kept for the releases that cannot wait.
    let reserved: Int
    /// The shortest gap between two live sends on this connection, whichever
    /// slider they come from.
    ///
    /// The minute quota is not the only limit. On 2026-12-18 a `lamp15` given
    /// sixteen commands in about five seconds over TCP — well inside sixty a
    /// minute — stopped answering altogether, timed the socket out and took
    /// about thirty seconds to accept a connection again. Effects already step
    /// at one a second for the same reason, so live values do too.
    let minGap: Duration

    /// When each send in the current `window` went out, oldest first.
    private(set) var sends: [ContinuousClock.Instant] = []

    init(limit: Int = 40, window: Duration = .seconds(60), reserved: Int = 1,
         minGap: Duration = .zero) {
        self.limit = limit
        self.window = window
        self.reserved = reserved
        self.minGap = minGap
    }

    /// The first instant a live value may go out, or `nil` if one may now.
    ///
    /// A live value gets `limit - reserved` of the window: the rest is kept
    /// for ``CommandPacer/finish(with:at:budget:)``, which always sends, so
    /// a minute that was all drags still ends inside the limit.
    func nextLiveSlot() -> ContinuousClock.Instant? {
        let quota = nextSlot(within: max(1, limit - reserved))
        // May lie in the past; callers compare it with now.
        guard minGap > .zero, let last = sends.last else { return quota }
        let gap = last + minGap
        return quota.map { max($0, gap) } ?? gap
    }

    /// The first instant one more send keeps the window at or under `cap`, or
    /// `nil` if it already does. For a final value while something else —
    /// screen matching — is also recorded here and the cap is the connection's.
    func nextSlot(within cap: Int, at now: ContinuousClock.Instant? = nil) -> ContinuousClock.Instant? {
        let live = now.map { now in sends.filter { now - $0 < window } } ?? sends
        guard live.count >= cap else { return nil }
        // The send that has to age out of the window before another fits.
        return live[live.count - cap] + window
    }

    /// Counts a send. Pruned here too, because screen matching records every
    /// frame for as long as it runs and nothing else may come along to prune.
    mutating func record(at now: ContinuousClock.Instant) {
        prune(at: now)
        sends.append(now)
    }

    mutating func prune(at now: ContinuousClock.Instant) {
        sends.removeAll { now - $0 >= window }
    }
}

/// Decides when a value from one dragged slider may go out to the light.
///
/// A slider sending on every tick would spend the device's sixty commands a
/// minute in a couple of seconds, after which it silently drops everything —
/// including the value the user let go at. Sending only on release keeps well
/// inside the quota but makes the light jump once, after the hand has stopped.
///
/// So a drag sends at most every `minInterval`, the value in between is kept
/// (latest wins) for the next opening, and a long drag slows further once the
/// light's shared ``CommandBudget`` is spent.
///
/// Pure: no timers and no I/O, so it can be tested with made-up instants. The
/// controller owns the clock, the budget and the trailing send; see
/// ``LightController/setBrightness(_:pacing:)``.
struct CommandPacer {

    let minInterval: Duration

    /// When this field last sent, for the interval and for the fade.
    private var lastSendTime: ContinuousClock.Instant?
    /// What this gesture last sent; `nil` once the gesture has finished.
    private var lastSent: Int?
    /// The newest value not yet sent, waiting for the next opening.
    private(set) var pending: Int?

    init(minInterval: Duration = .milliseconds(250)) {
        self.minInterval = minInterval
    }

    /// Every drag tick. Returns the value to send now, or `nil` when it has to
    /// wait — kept as pending, replacing whatever was pending before.
    mutating func offer(_ value: Int, at now: ContinuousClock.Instant,
                        budget: inout CommandBudget) -> Int? {
        budget.prune(at: now)
        // A slider reports fractions; many ticks round to the value already out.
        guard value != lastSent else {
            pending = nil
            return nil
        }
        pending = value
        guard let opening = earliestSend(budget: budget), opening > now else {
            return send(value, at: now, budget: &budget)
        }
        return nil
    }

    /// On release. Returns the final value unless the light already has it.
    ///
    /// - Parameter value: the value let go at; `nil` to deliver whatever is
    ///   pending.
    ///
    /// Ignores both the interval and the budget: the final value is where the
    /// user let go, and losing it leaves the light somewhere they did not put
    /// it. It still counts toward the budget, so the next drag pays for it.
    ///
    /// Ends the gesture: what it sent is forgotten, because by the time of the
    /// next one the light may have been changed elsewhere, and the same value
    /// then is a real request rather than a repeat.
    mutating func finish(with value: Int? = nil, at now: ContinuousClock.Instant,
                         budget: inout CommandBudget) -> Int? {
        budget.prune(at: now)
        defer { endGesture() }
        if let value { pending = value }
        guard let value = pending, value != lastSent else { return nil }
        return send(value, at: now, budget: &budget)
    }

    /// Keeps `value` as the one to send next without sending it — for a final
    /// value that has to wait for room in the minute.
    mutating func hold(_ value: Int) {
        pending = value
    }

    /// Ends the gesture without sending anything — for a light that is off,
    /// which would refuse the value.
    mutating func endGesture() {
        pending = nil
        lastSent = nil
    }

    /// When a pending value may next go out; `nil` if nothing is pending.
    func nextSendTime(budget: CommandBudget) -> ContinuousClock.Instant? {
        guard pending != nil else { return nil }
        return earliestSend(budget: budget)
    }

    /// The `smooth` duration for a send at `now`, in milliseconds.
    ///
    /// Matched to the gap since the previous send, so each fade ends about when
    /// the next one starts and a paced drag reads as one continuous movement
    /// instead of a series of steps. Clamped: below 30 ms the device treats it
    /// as a jump anyway, and above a second a single change starts to feel late.
    func transitionMs(at now: ContinuousClock.Instant) -> Int {
        guard let previous = lastSendTime else { return 500 }
        let gap = now - previous
        let ms = Int(gap.components.seconds * 1000
                     + gap.components.attoseconds / 1_000_000_000_000_000)
        return min(1000, max(30, ms))
    }

    // MARK: - Private

    /// The first instant both rules allow a send; `nil` if one is allowed at once.
    private func earliestSend(budget: CommandBudget) -> ContinuousClock.Instant? {
        let interval = lastSendTime.map { $0 + minInterval }
        guard let slot = budget.nextLiveSlot() else { return interval }
        guard let interval else { return slot }
        return max(interval, slot)
    }

    private mutating func send(_ value: Int, at now: ContinuousClock.Instant,
                               budget: inout CommandBudget) -> Int {
        budget.record(at: now)
        lastSendTime = now
        lastSent = value
        pending = nil
        return value
    }
}
