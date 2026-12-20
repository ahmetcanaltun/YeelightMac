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
///
/// `Codable` because the four below are no longer the whole story: anything the
/// user has arrived at by hand can be kept, and what they arrived at includes
/// the colour of each section.
struct Preset: Identifiable, Codable, Equatable {

    /// What the background light should do, for devices that have one.
    enum Background: Codable, Equatable {
        case off
        case scene(LightScene)
    }

    let id: String

    /// A plain `String` rather than a `LocalizedStringKey`, which is not
    /// storable. The four built-in names are catalogue keys; the user's are
    /// their own words and are shown as typed. See ``displayName``.
    ///
    /// Presets saved by earlier versions also carry an `icon`, which nothing
    /// draws any more; the synthesized decoder ignores keys it does not know,
    /// so they still load.
    var name: String

    /// Built-in presets cannot be renamed or deleted — there would be no way to
    /// get them back.
    var isBuiltIn = false

    let main: LightScene
    let background: Background

    /// One colour per section, for a preset saved from a light that has them.
    ///
    /// Applied *after* the scene rather than with it: there is no one command
    /// that carries both, and a colour reaching a light that is still off is
    /// rejected. See ``LightController/apply(_:)``.
    var segments: [Int]?

    /// Built-in names go through the catalogue; a user's name is shown
    /// verbatim, so a scene they called "Work" is not quietly translated.
    var displayName: Text {
        isBuiltIn ? Text(LocalizedStringKey(name)) : Text(verbatim: name)
    }

    static let all: [Preset] = [
        Preset(id: "work", name: "Work", isBuiltIn: true,
               main: .colorTemperature(kelvin: 5000, brightness: 100),
               background: .off),

        Preset(id: "reading", name: "Reading", isBuiltIn: true,
               main: .colorTemperature(kelvin: 4000, brightness: 60),
               background: .off),

        Preset(id: "gaming", name: "Gaming", isBuiltIn: true,
               main: .colorTemperature(kelvin: 6500, brightness: 80),
               background: .scene(.color(rgb: 0x800080, brightness: 100))),

        Preset(id: "cozy", name: "Cozy", isBuiltIn: true,
               main: .colorTemperature(kelvin: 2700, brightness: 30),
               background: .scene(.color(rgb: 0xFF4500, brightness: 30)))
    ]

    /// The light exactly as it is now.
    ///
    /// The main light is kept the way it is showing: a colour if the device
    /// reports it is in colour mode — a bulb set to red stays red — and a
    /// colour temperature otherwise.
    static func capturing(_ state: LightState, segmentCount: Int?, name: String) -> Preset {
        let background: Background = state.backgroundIsOn
            ? .scene(.color(rgb: state.backgroundRGB ?? 0xFFFFFF,
                            brightness: max(1, state.backgroundBrightness)))
            : .off

        // Only a full set is worth keeping. A single streamed colour is not the
        // sections, and a short array would be applied to the wrong ones.
        //
        // Not kept at all while the ambilight is off: every light with sections
        // so far carries its colour on the background channel, so those colours
        // would be a promise about an endpoint the preset itself switches off.
        let segments = segmentCount.flatMap { count in
            state.backgroundIsOn && state.segmentColors.count == count
                ? state.segmentColors : nil
        }

        let brightness = max(1, state.brightness)
        let main: LightScene
        if state.mainShowsColor, let rgb = state.rgb {
            main = .color(rgb: rgb, brightness: brightness)
        } else {
            main = .colorTemperature(kelvin: state.colorTemperature, brightness: brightness)
        }

        return Preset(id: UUID().uuidString,
                      name: name,
                      main: main,
                      background: background,
                      segments: segments)
    }
}

extension Preset {
    /// Whether the light is showing this preset right now.
    ///
    /// Compared field by field against what the preset sets, so the favourite
    /// that was pressed stays lit until something actually moves the light
    /// away from it — and lights up on its own if the light gets there by
    /// another route. `hasBackground` is false for a light with no ambilight,
    /// where the preset's background half was never sent.
    func matches(_ state: LightState, hasBackground: Bool) -> Bool {
        guard state.isOn, state.brightness == main.brightness else { return false }
        switch main {
        case .color(let rgb, _):
            guard state.mainShowsColor, state.rgb == rgb else { return false }
        case .colorTemperature(let kelvin, _):
            guard !state.mainShowsColor, state.colorTemperature == kelvin else { return false }
        case .hsv, .autoDelayOff:
            return false
        }
        if let segments, hasBackground, state.segmentColors != segments { return false }
        guard hasBackground else { return true }

        switch background {
        case .off:
            return !state.backgroundIsOn
        case .scene(let scene):
            guard state.backgroundIsOn, state.backgroundBrightness == scene.brightness else {
                return false
            }
            if case .color(let rgb, _) = scene { return state.backgroundRGB == rgb }
            return true
        }
    }

    /// One line of what the preset does, for the window's scene cards:
    /// "60% · 4000K · Ambilight off".
    var summary: String {
        var parts = ["\(main.brightness)%"]
        if let kelvin = main.colorTemperature {
            parts.append("\(kelvin)K")
        } else if case .color(let rgb, _) = main {
            parts.append(rgb.hexColour)
        }
        switch background {
        case .off:
            parts.append(String(localized: "Ambilight off"))
        case .scene(let scene):
            if case .color(let rgb, _) = scene {
                parts.append(rgb.hexColour)
            } else {
                parts.append(String(localized: "Ambilight on"))
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// The presets on offer: the four built in, plus whatever the user has kept.
///
/// Stored in `UserDefaults` as JSON. Presets are small, few, and worth nothing
/// to anyone but their owner, which is the shape a defaults entry fits.
@MainActor
final class PresetStore: ObservableObject {

    private static let storageKey = "presets.custom"

    @Published private(set) var custom: [Preset]

    /// Built-ins first, then the user's in the order they were saved. A preset
    /// that moves around between launches is one nobody can build a habit on.
    var all: [Preset] { Preset.all + custom }

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let saved = try? JSONDecoder().decode([Preset].self, from: data) else {
            custom = []
            return
        }
        custom = saved
    }

    func add(_ preset: Preset) {
        custom.append(preset)
        persist()
    }

    func rename(_ preset: Preset, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = custom.firstIndex(where: { $0.id == preset.id }) else {
            return
        }
        custom[index].name = name
        persist()
    }

    /// A preset that was just deleted, and where it sat.
    ///
    /// Deleting is one click in a context menu with nothing between it and a
    /// preset somebody built by hand and named — the one thing in this app that
    /// cannot be recovered from the light itself. A confirmation cannot be the
    /// answer here: this panel is often a menu bar popover, and a modal thrown
    /// from one takes the popover with it. So the delete stays instant and is
    /// taken back instead.
    ///
    /// One deep and in memory only. This is for the second after a wrong click,
    /// not a history.
    struct Removal: Equatable {
        let preset: Preset
        let index: Int
    }

    @Published private(set) var lastRemoved: Removal?

    func remove(_ preset: Preset) {
        guard let index = custom.firstIndex(where: { $0.id == preset.id }) else { return }
        lastRemoved = Removal(preset: custom.remove(at: index), index: index)
        persist()
    }

    /// Puts it back where it was, so the row does not reappear at the end of
    /// the grid — the order is the one thing a habit is built on.
    func undoRemove() {
        guard let removal = lastRemoved else { return }
        custom.insert(removal.preset, at: min(removal.index, custom.count))
        lastRemoved = nil
        persist()
    }

    func forgetRemoval() {
        lastRemoved = nil
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(custom) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}
