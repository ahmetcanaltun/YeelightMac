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
    /// storable. The four built-in names are catalogue keys and the user's are
    /// their own words; ``displayName`` looks both up, and a name with no entry
    /// comes back unchanged.
    var name: String

    var icon: String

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

    var displayName: LocalizedStringKey { LocalizedStringKey(name) }

    static let all: [Preset] = [
        Preset(id: "work", name: "Work", icon: "briefcase", isBuiltIn: true,
               main: .colorTemperature(kelvin: 5000, brightness: 100),
               background: .off),

        Preset(id: "reading", name: "Reading", icon: "book", isBuiltIn: true,
               main: .colorTemperature(kelvin: 4000, brightness: 60),
               background: .off),

        Preset(id: "gaming", name: "Gaming", icon: "gamecontroller", isBuiltIn: true,
               main: .colorTemperature(kelvin: 6500, brightness: 80),
               background: .scene(.color(rgb: 0x800080, brightness: 100))),

        Preset(id: "cozy", name: "Cozy", icon: "cup.and.saucer", isBuiltIn: true,
               main: .colorTemperature(kelvin: 2700, brightness: 30),
               background: .scene(.color(rgb: 0xFF4500, brightness: 30)))
    ]

    /// The light exactly as it is now.
    ///
    /// The main light is stored as a colour temperature because that is what
    /// every light this app has met can do; a light whose main channel is RGB
    /// keeps its colour in the ambilight half, which is where its colour lives.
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

        return Preset(id: UUID().uuidString,
                      name: name,
                      icon: "star",
                      main: .colorTemperature(kelvin: state.colorTemperature,
                                              brightness: max(1, state.brightness)),
                      background: background,
                      segments: segments)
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
