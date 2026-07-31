//
//  ProductFacts.swift
//  YeelightMac
//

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
}
