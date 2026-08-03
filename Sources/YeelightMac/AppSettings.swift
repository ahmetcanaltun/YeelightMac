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
    }

    /// Whether opening the app should connect to the light it was last on.
    ///
    /// On by default: an app you have to tell to connect every morning is a
    /// worse remote control than the switch on the lamp.
    @Published var connectOnLaunch: Bool {
        didSet { UserDefaults.standard.set(connectOnLaunch, forKey: Key.connectOnLaunch) }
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
        launchAtLogin = SMAppService.mainApp.status == .enabled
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
