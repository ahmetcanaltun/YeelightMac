//
//  AppSettings.swift
//  YeelightMac
//

import SwiftUI
import ServiceManagement
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "Settings")

/// The preferences that are genuinely the user's to make.
///
/// What used to be on the settings page was which sections the popover showed —
/// a question that only existed because there were two surfaces to disagree.
/// With one panel there is nothing there to configure, so this is the real list:
/// three choices about what the app does when nobody is looking at it.
///
/// A singleton because `AppViewModel` reads it during its own initialisation,
/// before any view exists to inject it. It is still handed to the views as an
/// environment object rather than reached for globally.
@MainActor
final class AppSettings: ObservableObject {

    static let shared = AppSettings()

    private enum Key {
        static let connectOnLaunch = "settings.connectOnLaunch"
        static let keepEffectsWhenPanelCloses = "settings.keepEffectsWhenPanelCloses"
        static let followSleep = "settings.followSleep"
        static let followDaylight = "settings.followDaylight"
        static let dayHour = "settings.daylight.dayHour"
        static let nightHour = "settings.daylight.nightHour"
        static let screenSaturation = "settings.screenMatch.saturation"
        static let screenGamma = "settings.screenMatch.gamma"
        static let globalHotkeys = "settings.globalHotkeys"
        /// Read by the system, not by us. Setting it for our own defaults domain
        /// overrides the language *for this app only*.
        static let languages = "AppleLanguages"
    }

    /// Which language the interface is in.
    ///
    /// Following the Mac is the right default, but it is not always the right
    /// answer: plenty of people run their system in one language and want their
    /// tools in another, and this app is fully translated in both.
    enum Language: String, CaseIterable, Identifiable {
        case system
        case english = "en"
        case turkish = "tr"

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .system: "Same as the Mac"
            // Each language names itself, which is the one label that does not
            // need translating and is readable whichever way this is set.
            case .english: "English"
            case .turkish: "Türkçe"
            }
        }
    }

    /// Takes effect on the next launch: the bundle's strings are chosen when the
    /// app starts, and nothing short of relaunching re-reads them.
    @Published var language: Language {
        didSet {
            let defaults = UserDefaults.standard
            switch language {
            case .system: defaults.removeObject(forKey: Key.languages)
            case .english, .turkish: defaults.set([language.rawValue], forKey: Key.languages)
            }
        }
    }

    /// Quits and starts again, so a language change is visible now rather than
    /// tomorrow. A new instance is asked for explicitly, because the old one is
    /// still running at the moment the request is made.
    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: configuration) { _, error in
            if let error {
                logger.error("Relaunch failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    /// Whether opening the app should connect to the light it was last on.
    ///
    /// On by default: an app you have to tell to connect every morning is a
    /// worse remote control than the switch on the lamp.
    @Published var connectOnLaunch: Bool {
        didSet { UserDefaults.standard.set(connectOnLaunch, forKey: Key.connectOnLaunch) }
    }

    /// Whether the light follows the Mac to sleep and back.
    ///
    /// On by default, because the alternative is a lamp that burns all night
    /// behind a dark monitor — which is the thing a light bar owner notices
    /// first. Only what was on comes back on.
    @Published var followSleep: Bool {
        didSet { UserDefaults.standard.set(followSleep, forKey: Key.followSleep) }
    }

    /// Whether the light's colour temperature follows the time of day.
    ///
    /// Off by default, unlike the sleep setting: this one changes the light
    /// while the user is looking at it, and an app that starts rewriting a
    /// carefully chosen temperature on its own is an app that gets uninstalled.
    @Published var followDaylight: Bool {
        didSet { UserDefaults.standard.set(followDaylight, forKey: Key.followDaylight) }
    }

    /// The two hours the ramp is anchored to. See ``DaylightSchedule``.
    @Published var daylight: DaylightSchedule {
        didSet {
            let defaults = UserDefaults.standard
            defaults.set(daylight.dayHour, forKey: Key.dayHour)
            defaults.set(daylight.nightHour, forKey: Key.nightHour)
        }
    }

    /// How strongly screen matching pulls the sampled colour away from grey.
    /// Screen averages are naturally desaturated, so the default already boosts
    /// this; the slider is for taste beyond that. See ``ScreenColorMath``.
    @Published var screenMatchSaturation: Double {
        didSet { UserDefaults.standard.set(screenMatchSaturation, forKey: Key.screenSaturation) }
    }

    /// Bends the brightness curve screen matching sends. 1 is unchanged; below 1
    /// lifts a mostly dark or grey desktop instead of leaving the light dim.
    @Published var screenMatchGamma: Double {
        didSet { UserDefaults.standard.set(screenMatchGamma, forKey: Key.screenGamma) }
    }

    /// Whether ⌃⌥⌘L / E / ↑ / ↓ reach the light from anywhere on the Mac.
    ///
    /// Off by default: this claims a chord system-wide the moment it is on,
    /// and that is not something to start doing on the user's Mac without
    /// being asked, unlike a setting that only changes what the light does.
    @Published var globalHotkeysEnabled: Bool {
        didSet { UserDefaults.standard.set(globalHotkeysEnabled, forKey: Key.globalHotkeys) }
    }

    /// Whether an effect generated here keeps running once the panel is closed.
    ///
    /// Only applies to *our* effects. A colour flow handed to the device is the
    /// device's business and keeps going even when the app quits, so stopping it
    /// on a closing panel would be a different and much ruder promise.
    @Published var keepEffectsWhenPanelCloses: Bool {
        didSet {
            UserDefaults.standard.set(keepEffectsWhenPanelCloses,
                                      forKey: Key.keepEffectsWhenPanelCloses)
        }
    }

    /// Read back from the login-item service rather than stored: the user can
    /// also turn this off in System Settings, and a copy in `UserDefaults` would
    /// then be wrong with no way of noticing.
    @Published var launchAtLogin: Bool {
        didSet {
            guard !isRestoring else { return }
            do {
                if launchAtLogin {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchAtLoginError = nil
            } catch {
                logger.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
                launchAtLoginError = error.localizedDescription
                // The switch has to go back to what the system actually thinks,
                // or it sits there claiming something that did not happen.
                isRestoring = true
                launchAtLogin = oldValue
                isRestoring = false
            }
        }
    }

    @Published private(set) var launchAtLoginError: String?

    /// Guards the revert above from re-entering `didSet`.
    private var isRestoring = false

    private init() {
        let defaults = UserDefaults.standard
        // Absent means "never set", which for both of these is the on position.
        connectOnLaunch = defaults.object(forKey: Key.connectOnLaunch) as? Bool ?? true
        keepEffectsWhenPanelCloses =
            defaults.object(forKey: Key.keepEffectsWhenPanelCloses) as? Bool ?? true
        followSleep = defaults.object(forKey: Key.followSleep) as? Bool ?? true
        followDaylight = defaults.object(forKey: Key.followDaylight) as? Bool ?? false

        var schedule = DaylightSchedule()
        if let day = defaults.object(forKey: Key.dayHour) as? Double { schedule.dayHour = day }
        if let night = defaults.object(forKey: Key.nightHour) as? Double {
            schedule.nightHour = night
        }
        daylight = schedule
        screenMatchSaturation =
            defaults.object(forKey: Key.screenSaturation) as? Double ?? ScreenColorMath.saturationBoost
        screenMatchGamma = defaults.object(forKey: Key.screenGamma) as? Double ?? 1.0
        globalHotkeysEnabled = defaults.object(forKey: Key.globalHotkeys) as? Bool ?? false
        launchAtLogin = SMAppService.mainApp.status == .enabled

        // The system writes this key too, with the full list of languages the
        // Mac prefers. Only a single entry is ours; anything else is the Mac's
        // own answer and means "same as the Mac".
        let stored = defaults.stringArray(forKey: Key.languages) ?? []
        language = stored.count == 1 ? (Language(rawValue: stored[0]) ?? .system) : .system
    }

    /// Re-reads the login-item state, for when the panel comes back after a trip
    /// to System Settings.
    func refreshLaunchAtLogin() {
        let enabled = SMAppService.mainApp.status == .enabled
        guard enabled != launchAtLogin else { return }
        isRestoring = true
        launchAtLogin = enabled
        isRestoring = false
    }
}
