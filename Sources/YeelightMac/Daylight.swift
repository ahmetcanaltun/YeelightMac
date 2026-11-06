//
//  Daylight.swift
//  YeelightMac
//

import Foundation
import YeelightKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "Daylight")

/// What colour temperature the light should be at a given moment.
///
/// Deliberately built from two hours the user gives rather than from sunrise
/// and sunset: those need a location, a location needs a permission, and a
/// permission prompt for "what time do you go to bed" is a bad trade. Someone
/// who works nights wants their own hours anyway.
///
/// A pure value with no clock of its own, so every case below can be tested at
/// three in the afternoon.
struct DaylightSchedule: Equatable {

    /// The hour the light is at its coolest, and the hour it is at its warmest.
    /// Fractional, so half past counts.
    var dayHour: Double = 12
    var nightHour: Double = 22

    /// The ends of the ramp. The device's own limits, which is also roughly
    /// noon daylight and a domestic tungsten bulb.
    var dayKelvin: Int = 5000
    var nightKelvin: Int = 2700

    static let kelvinRange = 1700...6500

    /// The temperature for a moment, easing between the two anchors.
    ///
    /// The easing is a cosine rather than a straight line so the change is
    /// slowest at each end. A linear ramp is most obvious exactly where the
    /// light is supposed to be settled.
    func kelvin(at date: Date, calendar: Calendar = .current) -> Int {
        let now = Self.hours(of: date, calendar: calendar)
        let day = Self.wrapped(dayHour)
        let night = Self.wrapped(nightHour)

        // Both anchors at the same hour is a schedule with no ramp in it.
        guard day != night else { return clamped(dayKelvin) }

        let untilDay = Self.forward(from: now, to: day)
        let untilNight = Self.forward(from: now, to: night)

        if untilDay <= untilNight {
            // Warming behind us, cooling ahead: we are between night and day.
            let span = Self.forward(from: night, to: day)
            return interpolated(from: nightKelvin, to: dayKelvin,
                                progress: 1 - untilDay / span)
        } else {
            let span = Self.forward(from: day, to: night)
            return interpolated(from: dayKelvin, to: nightKelvin,
                                progress: 1 - untilNight / span)
        }
    }

    private func interpolated(from start: Int, to end: Int, progress: Double) -> Int {
        let p = min(1, max(0, progress))
        let eased = 0.5 - 0.5 * cos(.pi * p)
        return clamped(Int((Double(start) + (Double(end) - Double(start)) * eased).rounded()))
    }

    private func clamped(_ kelvin: Int) -> Int {
        min(Self.kelvinRange.upperBound, max(Self.kelvinRange.lowerBound, kelvin))
    }

    /// Hours since midnight, fractional.
    private static func hours(of date: Date, calendar: Calendar) -> Double {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }

    private static func wrapped(_ hour: Double) -> Double {
        let value = hour.truncatingRemainder(dividingBy: 24)
        return value < 0 ? value + 24 : value
    }

    /// How many hours forward from `a` to `b` around a 24-hour circle, so a
    /// schedule that crosses midnight needs no special case.
    private static func forward(from a: Double, to b: Double) -> Double {
        let difference = (b - a).truncatingRemainder(dividingBy: 24)
        return difference < 0 ? difference + 24 : difference
    }
}

/// Keeps the light on the schedule.
///
/// Two behaviours from one rule. Through the day the temperature drifts, and
/// the first time the light comes on each day it arrives already correct rather
/// than at whatever it was left at last night — which is the half people
/// actually notice, because nobody watches a lamp shift by 40 K.
///
/// It never argues with anything else that writes colour: screen matching, an
/// effect, or sections the user has coloured by hand all take the light, and a
/// clock is the one source that can afford to wait.
@MainActor
final class DaylightTracker: ObservableObject {

    /// What the tracker is doing, so the panel can say so.
    ///
    /// "Is this working?" is not answerable from a switch: the tracker spends
    /// most of its time deliberately doing nothing — the light is off, or
    /// something with a better claim on the colour is running — and silence
    /// looks identical to a bug. Each case is a reason.
    enum Activity: Equatable {
        case off
        case disconnected
        /// Screen matching or an effect owns the colour; a clock waits.
        case waitingForAnotherSource
        /// Nothing to warm: the light is off.
        case waitingForTheLight
        /// Somebody set a colour themselves, and that outranks the clock until
        /// the light is next switched on.
        case pausedByHand
        case tracking
    }

    @Published private(set) var activity: Activity = .off

    /// When a temperature was last actually sent. The one fact that separates
    /// "running" from "running and doing something".
    @Published private(set) var lastApplied: Date?

    /// What the schedule asks for right now, whether or not it is being applied.
    var targetKelvin: Int { AppSettings.shared.daylight.kelvin(at: Date()) }

    private weak var controller: LightController?
    private var timer: Timer?

    /// The last temperature actually sent, so an unchanged one is not resent.
    private var lastSentKelvin: Int?

    /// The day whose first switch-on has already been handled.
    private var lastAppliedDay: Date?

    /// Set while this object is the one sending, so its own commands are not
    /// mistaken for someone reaching for the slider.
    private var isApplying = false

    /// Stands down until the light is next switched on.
    private var pausedByHand = false

    /// How often the drift is reconsidered.
    ///
    /// A minute rather than five, now that the panel shows what the tracker is
    /// doing: most ticks send nothing — the temperature has to have moved by
    /// ``worthSending`` first — but each one refreshes the reason it is idle,
    /// and a state that is a five-minute-old answer to "is this working?" is
    /// not much of an answer. In practice a ten-hour ramp still sends roughly
    /// once every forty minutes.
    private static let interval: TimeInterval = 60

    /// Nothing is sent for a difference smaller than this. The eye cannot see
    /// 40 K, and the command still costs quota and a notification back.
    private static let worthSending = 150

    init() {}

    deinit { timer?.invalidate() }

    /// Points the tracker at the light currently selected. A device switch
    /// starts the day again, since nothing has been applied to this one.
    func follow(_ controller: LightController?) {
        self.controller = controller
        lastSentKelvin = nil
        lastAppliedDay = nil
        pausedByHand = false
        apply(force: false)
    }

    func start() {
        stop()
        // Tolerance lets the system coalesce this with other timers; five
        // minutes either way means nothing to a lamp.
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply(force: false) }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        apply(force: false)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastSentKelvin = nil
        pausedByHand = false
        activity = .off
    }

    /// Called when a colour or temperature was set by hand.
    ///
    /// A clock has no business overwriting a choice somebody just made, so it
    /// stops until the light is next switched on — which is also the moment the
    /// day is supposed to reassert itself.
    func colorSetByHand() {
        guard !isApplying, AppSettings.shared.followDaylight else { return }
        pausedByHand = true
        lastSentKelvin = nil
        activity = .pausedByHand
        logger.info("Daylight stood down: the colour was set by hand")
    }

    /// Called when the light has just been switched on.
    ///
    /// The first switch-on of a day is the moment worth acting on, and it is
    /// also the one that cannot be caught while the app is closed — a lamp
    /// switched on by its own button with nothing watching arrives at whatever
    /// it was left at. An accepted limit.
    func lightSwitchedOn() {
        pausedByHand = false
        let today = Calendar.current.startOfDay(for: Date())
        guard lastAppliedDay != today else { return }
        lastAppliedDay = today
        apply(force: true)
    }

    /// - Parameter force: send even if the temperature has barely moved, which
    ///   is what the first switch-on of the day wants.
    private func apply(force: Bool) {
        let settings = AppSettings.shared
        guard settings.followDaylight else {
            activity = .off
            return
        }
        guard let controller, controller.status == .connected, controller.stateLoaded else {
            activity = .disconnected
            return
        }

        // Everything else that writes colour outranks a clock.
        guard !controller.ambient.isRunning, !controller.isRunningEffect else {
            activity = .waitingForAnotherSource
            return
        }
        guard controller.state.isOn || controller.state.backgroundIsOn else {
            activity = .waitingForTheLight
            return
        }
        guard !pausedByHand else {
            activity = .pausedByHand
            return
        }
        activity = .tracking

        let kelvin = settings.daylight.kelvin(at: Date())
        if !force, let lastSentKelvin, abs(kelvin - lastSentKelvin) < Self.worthSending {
            return
        }

        var sent = false
        isApplying = true
        defer { isApplying = false }

        if controller.state.isOn, controller.state.colorTemperature != kelvin {
            controller.setColorTemperature(kelvin)
            sent = true
        }

        // The ambilight has no colour temperature of its own — it is an RGB
        // channel — so the same temperature has to be computed as a colour.
        // Skipped when the user has coloured the sections themselves, which is
        // a decision a clock should not overwrite.
        if controller.state.backgroundIsOn, controller.state.segmentColors.isEmpty {
            let rgb = ColorConversion.rgb(kelvin: kelvin)
            if controller.state.backgroundRGB != rgb {
                controller.setBackgroundColor(rgb: rgb)
                sent = true
            }
        }

        guard sent else { return }
        lastSentKelvin = kelvin
        lastApplied = Date()
        logger.debug("Daylight: \(kelvin, privacy: .public) K")
    }
}
