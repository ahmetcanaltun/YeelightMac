//
//  ProductFacts.swift
//  YeelightMac
//

import AppKit
import YeelightKit

/// Things about particular products that the protocol cannot be asked.
///
/// This exists because `YeelightKit` is a protocol library and knows nothing
/// about models. Almost everything the app needs is discoverable — a device
/// advertises its methods, and `get_prop` answers an empty string for a property
/// it does not have — so anything that ends up here should first have been
/// checked against those two.
///
/// What is left is genuinely unaskable. A light does not report how many
/// sections its backlight has, or what colour temperatures it accepts, and
/// getting either wrong is invisible: the device answers `ok` and does something
/// else, or rejects a value with a generic error.
///
/// Keyed on the model name only as a last resort. Two units of one model have
/// been seen advertising different method lists, so the model is never a
/// substitute for asking when asking is possible.
enum ProductFacts {
    static func usesMonitorLightIcon(for device: YeelightDevice) -> Bool {
        device.model?.lowercased() == "lamp15"
    }


    /// Independently colourable sections of the light, when we have counted them.
    ///
    /// `nil` means either that the device has no segments or that nobody has
    /// counted them yet — the caller should fall back to a single colour rather
    /// than guess a number, since an array of the wrong length is accepted
    /// silently and truncated.
    static func segmentCount(of device: YeelightDevice) -> Int? {
        guard !device.support.isEmpty, device.supports(.setSegmentRGB) else { return nil }
        switch device.model {
        case "lamp15": return 3     // counted on hardware, 2026-07-31
        default: return nil
        }
    }

    // MARK: - What it is

    /// The kinds of light Yeelight makes, keyed on the prefix of the model name.
    ///
    /// A prefix rather than a list of every model: the names already carry the
    /// family (`lamp15`, `color4`, `ceiling10`), and a list would go stale on
    /// the next product while a prefix keeps working. Getting this wrong costs
    /// nothing — it is a word and a picture, not a capability.
    enum Family: String, CaseIterable {
        case lightBar = "lamp"
        case deskLamp = "desklamp"
        case colourBulb = "color"
        case whiteBulb = "mono"
        case lightStrip = "strip"
        case ceiling = "ceiling"
        case bedside = "bslamp"

        /// What to call one when the exact product is not known.
        var typeName: String {
            switch self {
            case .lightBar: String(localized: "Light Bar")
            case .deskLamp: String(localized: "Desk Lamp")
            case .colourBulb: String(localized: "Colour Bulb")
            case .whiteBulb: String(localized: "White Bulb")
            case .lightStrip: String(localized: "Light Strip")
            case .ceiling: String(localized: "Ceiling Light")
            case .bedside: String(localized: "Bedside Lamp")
            }
        }

        var symbol: String {
            switch self {
            case .lightBar: "light.panel.fill"
            case .deskLamp: "lamp.desk.fill"
            case .colourBulb: "lightbulb.led.fill"
            case .whiteBulb: "lightbulb.fill"
            case .lightStrip: "light.strip.2.fill"
            case .ceiling: "lamp.ceiling.fill"
            case .bedside: "lamp.table.fill"
            }
        }
    }

    /// Products confirmed on hardware. Anything else is described by its family.
    ///
    /// Deliberately short. A guessed marketing name is worse than an honest
    /// "Light Bar": it reads as a fact and nobody thinks to check it.
    private static let productNames: [String: String] = [
        "lamp15": "Monitor Light Bar Pro"   // confirmed 2026-07-31
    ]

    /// Longest prefix wins, so `desklamp` is not read as a `lamp`.
    static func family(of device: YeelightDevice) -> Family? {
        guard let model = device.model?.lowercased() else { return nil }
        return Family.allCases
            .filter { model.hasPrefix($0.rawValue) }
            .max { $0.rawValue.count < $1.rawValue.count }
    }

    /// What to call this light on screen.
    ///
    /// In order: the name its owner gave it, the product it is, the kind of
    /// thing it is, and finally "Yeelight" with its address. The last one is
    /// still better than a bare IP — it says what the row *is* — and the model
    /// code stays on the second line either way, because that is the string
    /// worth quoting when something does not work.
    static func title(of device: YeelightDevice) -> String {
        if let name = device.name, !name.isEmpty { return name }
        if let model = device.model?.lowercased(), let product = productNames[model] {
            return product
        }
        if let family = family(of: device) { return family.typeName }
        return "Yeelight \(device.host)"
    }

    /// The symbol for this kind of light, checked before it is handed to
    /// SwiftUI: a name that does not exist on this macOS draws an empty square,
    /// which is the quietest way for a mistake to reach the screen.
    static func symbol(of device: YeelightDevice) -> String {
        let fallback = "lightbulb.fill"
        guard let candidate = family(of: device)?.symbol else { return fallback }
        let exists = NSImage(systemSymbolName: candidate, accessibilityDescription: nil) != nil
        return exists ? candidate : fallback
    }
}

extension YeelightDevice {
    /// The name to show. See ``ProductFacts/title(of:)``.
    var title: String { ProductFacts.title(of: self) }

    /// The SF Symbol for this kind of light. See ``ProductFacts/symbol(of:)``.
    var symbolName: String { ProductFacts.symbol(of: self) }
}
