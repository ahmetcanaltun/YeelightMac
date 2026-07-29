//
//  Models.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import Foundation

struct YeelightDevice: Identifiable, Hashable, Codable {
    var id: String // Use "ip:port" as ID
    var ip: String
    var port: UInt16
    var name: String?
    var model: String?
    var fw_ver: String?
    var support: [String] = [] // Supported methods
    var lastSeen: Date = Date()
    
    // UI Helpers
    var displayName: String {
        return name?.isEmpty == false ? name! : ip
    }
    
    func supports(_ method: String) -> Bool {
        return support.contains(method)
    }
    
    static func == (lhs: YeelightDevice, rhs: YeelightDevice) -> Bool {
        return lhs.id == rhs.id
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

enum ConnectionStatus: String, CaseIterable {
    case disconnected = "Offline"
    case connecting = "Connecting..."
    case connected = "Connected"
    case error = "Error"

    /// The raw values double as localization keys. `Text(String)` does not
    /// localize, so anything user-facing has to go through this instead of
    /// reading `rawValue` directly.
    var localizedDescription: String {
        String(localized: String.LocalizationValue(rawValue))
    }
}

struct YeelightState {
    var power: Bool = false
    var brightness: Int = 50 // 1-100
    var ct: Int = 4000 // 1700-6500
    var rgb: Int? // 0xRRGGBB
    var colorMode: Int = 2 // 1: RGB, 2: CT, 3: HSV
    
    // Background light state (for Monitor Light Bar Pro)
    var bgPower: Bool = false
    var bgBrightness: Int = 50
    var bgRgb: Int?
    var bgCt: Int = 4000
    var bgMode: Int = 0 // 0: unknown, 1: rgb, 2: ct
}
