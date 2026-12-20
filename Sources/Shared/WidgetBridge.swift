import Foundation

/// The app owns the connection and is the only writer. The widget can request
/// changes, but a button press alone is never evidence of a change in the light.
enum WidgetBridge {
    static let appGroupID = "LDLS3XMYC9.group.com.ahmetaltun.yeelightmac"
    static let kind = "YeelightWidget"
    private static let key = "widget.snapshot.v2"
    private static let defaults = UserDefaults(suiteName: appGroupID)

    enum Action: String, CaseIterable {
        case toggle, brighter, dimmer

        var notification: Notification.Name {
            Notification.Name("com.ahmetaltun.yeelightmac.widget.\(rawValue)")
        }
    }

    struct Snapshot: Codable, Equatable {
        var isOn: Bool
        var brightness: Int
        var deviceName: String
        var isConnected: Bool
        var deviceID: String
        var supportsBrightness: Bool
        var isLightBar = false

        static let offline = Snapshot(isOn: false, brightness: 0, deviceName: "YeelightMac",
                                      isConnected: false, deviceID: "", supportsBrightness: false)
        static let placeholder = Snapshot(isOn: true, brightness: 76, deviceName: "Monitor Light Bar Pro",
                                          isConnected: true, deviceID: "preview", supportsBrightness: true,
                                          isLightBar: true)

        func allows(_ action: Action, target: String) -> Bool {
            guard isConnected, !target.isEmpty, deviceID == target else { return false }
            switch action {
            case .toggle: return true
            case .brighter: return isOn && supportsBrightness && brightness < 100
            case .dimmer: return isOn && supportsBrightness && brightness > 1
            }
        }
    }

    static func read() -> Snapshot {
        guard let data = defaults?.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else { return .offline }
        return snapshot
    }

    static func write(_ snapshot: Snapshot) {
        // One value prevents mixing a new device's identity with the old power state.
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: key)
    }
}
