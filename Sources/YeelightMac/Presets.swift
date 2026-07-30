//
//  Presets.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// A named lighting state the user can apply in one tap.
///
/// Each preset is expressed as a ``LightScene`` rather than as a list of
/// commands, because a scene powers the light on *and* sets its values in a
/// single request. The old approach — `set_power` followed by `set_bright` and
/// `set_ct_abx` — loses the brightness whenever the adjustments reach a light
/// that is still off, which the spec rejects.
struct Preset: Identifiable {

    /// What the background light should do, for devices that have one.
    enum Background {
        case off
        case scene(LightScene)
    }

    let id: String
    /// A `LocalizedStringKey` so the literal below is extracted for translation;
    /// a key built at runtime would silently never be translated.
    let name: LocalizedStringKey
    let icon: String
    let main: LightScene
    let background: Background

    static let all: [Preset] = [
        Preset(id: "work", name: "Work", icon: "briefcase",
               main: .colorTemperature(kelvin: 5000, brightness: 100),
               background: .off),

        Preset(id: "reading", name: "Reading", icon: "book",
               main: .colorTemperature(kelvin: 4000, brightness: 60),
               background: .off),

        Preset(id: "gaming", name: "Gaming", icon: "gamecontroller",
               main: .colorTemperature(kelvin: 6500, brightness: 80),
               background: .scene(.color(rgb: 0x800080, brightness: 100))),

        Preset(id: "cozy", name: "Cozy", icon: "cup.and.saucer",
               main: .colorTemperature(kelvin: 2700, brightness: 30),
               background: .scene(.color(rgb: 0xFF4500, brightness: 30)))
    ]
}
