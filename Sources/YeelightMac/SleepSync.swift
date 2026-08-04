//
//  SleepSync.swift
//  YeelightMac
//

import AppKit
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "SleepSync")

/// Tells us when the Mac stops being looked at, and when it starts again.
///
/// Two pairs of notifications, not one. The screens sleeping is the common case
/// — a display gives up minutes before the machine does, and that is exactly the
/// moment a desk lamp should stop burning. The machine sleeping is the rarer one
/// but the one where a light left on stays on all night.
///
/// Both are collapsed into a single "asleep / awake" so callers do not have to
/// care which happened, and repeats of the same edge are dropped: the screens
/// sleeping and then the Mac sleeping is one going-to-sleep, not two.
@MainActor
final class SleepWatcher {

    private var observers: [NSObjectProtocol] = []
    private var isAsleep = false

    private let onSleep: () -> Void
    private let onWake: () -> Void

    init(onSleep: @escaping () -> Void, onWake: @escaping () -> Void) {
        self.onSleep = onSleep
        self.onWake = onWake

        let center = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.willSleepNotification, on: center, asleep: true)
        observe(NSWorkspace.screensDidSleepNotification, on: center, asleep: true)
        observe(NSWorkspace.didWakeNotification, on: center, asleep: false)
        observe(NSWorkspace.screensDidWakeNotification, on: center, asleep: false)
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
    }

    private func observe(_ name: Notification.Name,
                         on center: NotificationCenter,
                         asleep: Bool) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isAsleep != asleep else { return }
                self.isAsleep = asleep
                logger.debug("\(asleep ? "Asleep" : "Awake", privacy: .public) (\(name.rawValue, privacy: .public))")
                asleep ? self.onSleep() : self.onWake()
            }
        }
        observers.append(observer)
    }
}
