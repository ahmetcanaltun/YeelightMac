//
//  WidgetBridge.swift
//  Shared between YeelightMac and YeelightWidgetExtension
//

import Foundation

/// The contract between the app and its widget.
///
/// The widget process cannot talk to the light itself — it has no connection and
/// no discovery — so the app publishes a snapshot of the current state into a
/// shared App Group, and the widget's intents publish user requests back the
/// other way. The app is what actually sends anything to the device.
enum WidgetBridge {

    /// On macOS a non-sandboxed app addresses an App Group by its team-prefixed
    /// identifier, so the same string has to be used on both sides.
    static let appGroupID = "LDLS3XMYC9.group.com.ahmetaltun.yeelightmac"

    /// Resolved once. This used to be computed, so every publish built a fresh
    /// `UserDefaults` — cheap alone, wasteful at the rate a streaming light
    /// reports state.
    static let defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)

    enum Key {
        static let power = "widget.power"
        static let brightness = "widget.brightness"
        static let deviceName = "widget.deviceName"
        static let connected = "widget.connected"
    }

    /// Distributed notifications: the widget extension is a separate process, so
    /// this is how an intent reaches the running app.
    enum Notification {
        static let toggle = Foundation.Notification.Name("com.ahmetaltun.yeelightmac.toggleLight")
        static let setBrightness = Foundation.Notification.Name("com.ahmetaltun.yeelightmac.setBrightness")
    }

    /// Snapshot the widget renders.
    struct Snapshot: Equatable {
        var isOn: Bool
        var brightness: Int
        var deviceName: String
        var isConnected: Bool

        static let placeholder = Snapshot(isOn: true, brightness: 80,
                                          deviceName: "Yeelight", isConnected: true)
    }

    static func read() -> Snapshot {
        guard let defaults else { return .placeholder }
        return Snapshot(
            isOn: defaults.bool(forKey: Key.power),
            brightness: defaults.integer(forKey: Key.brightness),
            deviceName: defaults.string(forKey: Key.deviceName) ?? "Yeelight",
            isConnected: defaults.bool(forKey: Key.connected)
        )
    }

    static func write(isOn: Bool, brightness: Int, deviceName: String, isConnected: Bool) {
        guard let defaults else { return }
        defaults.set(isOn, forKey: Key.power)
        defaults.set(brightness, forKey: Key.brightness)
        defaults.set(deviceName, forKey: Key.deviceName)
        defaults.set(isConnected, forKey: Key.connected)
    }

    /// True when the App Group container actually resolved. On a free provisioning
    /// profile the entitlement may be silently dropped, in which case there is no
    /// point pretending the widget works.
    static var isAvailable: Bool {
        guard let defaults else { return false }
        let probe = "widget.probe"
        defaults.set(true, forKey: probe)
        let ok = defaults.bool(forKey: probe)
        defaults.removeObject(forKey: probe)
        return ok
    }
}
