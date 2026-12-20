//
//  PanelLayout.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// Something that can be offered as a one-press favourite in the menu bar.
///
/// `id` is written to `UserDefaults`, so it is a stored format: change one and
/// that element comes back starred.
struct PanelElement: Hashable {
    let id: String

    private init(_ id: String) { self.id = id }

    static func preset(_ preset: Preset) -> PanelElement {
        PanelElement("preset.\(preset.id)")
    }

    static func deviceEffect(_ effect: DeviceEffect) -> PanelElement {
        PanelElement("effect.\(effect.rawValue)")
    }

    static func livePattern(_ pattern: SegmentEffect.Pattern) -> PanelElement {
        PanelElement("pattern.\(pattern.rawValue)")
    }
}

/// One chip in the popover's favourites row.
enum Favourite: Identifiable, Equatable {
    case preset(Preset)
    case deviceEffect(DeviceEffect)
    case livePattern(SegmentEffect.Pattern)

    var element: PanelElement {
        switch self {
        case .preset(let preset): .preset(preset)
        case .deviceEffect(let effect): .deviceEffect(effect)
        case .livePattern(let pattern): .livePattern(pattern)
        }
    }

    var id: String { element.id }

    /// A `Text` rather than a key: a user's own scene name is shown verbatim.
    var title: Text {
        switch self {
        case .preset(let preset): preset.displayName
        case .deviceEffect(let effect): Text(effect.displayName)
        case .livePattern(let pattern): Text(pattern.displayName)
        }
    }
}

/// Which scenes and effects the popover offers as favourites.
///
/// The popover has room for four one-press chips and nothing else to arrange:
/// the old panel let every section, row and effect be switched off, which was
/// the answer to it being crowded. The split into a popover and a window is
/// the better answer, so what is left to choose is only which few things are
/// worth one press. Stored as what is *not* offered, so a scene saved later is
/// a candidate without anyone having to star it.
///
/// Under a key of its own rather than the old `panel.hidden`: that set was
/// mostly sections and rows of a panel that no longer exists, and reading it
/// here would offer every effect it had never hidden.
@MainActor
final class PanelLayout: ObservableObject {

    /// How many chips fit the popover's row at its width.
    nonisolated static let favouriteSlots = 4

    private static let key = "popover.favourites.hidden"

    /// What a fresh install offers: Work, Reading, Cozy and Rainbow — the
    /// approved design's row. Everything else is a star away in the window.
    ///
    /// Gaming is left out because it is the one built-in scene that needs an
    /// ambilight to mean anything; Rainbow is the one flow every colour light
    /// can run, live patterns included.
    static var hiddenByDefault: Set<String> {
        var hidden: Set<String> = ["preset.gaming"]
        for effect in DeviceEffect.allCases where effect != .rainbow {
            hidden.insert(PanelElement.deviceEffect(effect).id)
        }
        for pattern in SegmentEffect.Pattern.allCases {
            hidden.insert(PanelElement.livePattern(pattern).id)
        }
        return hidden
    }

    @Published private(set) var hidden: Set<String>

    /// Injectable only so the defaults-versus-empty distinction below can be
    /// tested; the app always uses the standard domain.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Absent means never arranged, which is not the same as "arranged to
        // offer everything" — that one has to survive as an empty set.
        guard let stored = defaults.stringArray(forKey: Self.key) else {
            hidden = Self.hiddenByDefault
            return
        }
        hidden = Set(stored)
    }

    func isHidden(_ element: PanelElement) -> Bool {
        hidden.contains(element.id)
    }

    /// Whether the element is starred, which is the window's word for it.
    func isFavourite(_ element: PanelElement) -> Bool { !isHidden(element) }

    func toggle(_ element: PanelElement) {
        if hidden.contains(element.id) {
            hidden.remove(element.id)
        } else {
            hidden.insert(element.id)
        }
        persist()
    }

    /// The chips for one device, in the order they are offered: scenes first,
    /// because they are what a person opens the popover to change, then the
    /// light's own flows, then the app's live patterns.
    ///
    /// Capability decides what is a candidate at all — a light with no colour
    /// is never offered Rainbow — and the stored arrangement decides among
    /// those. Only the first ``favouriteSlots`` survive, so starring a fifth
    /// thing leaves the row as it was until one of the four is unstarred.
    func favourites(presets: [Preset],
                    deviceEffects: Bool,
                    livePatterns: Bool,
                    limit: Int = PanelLayout.favouriteSlots) -> [Favourite] {
        var candidates = presets.map(Favourite.preset)
        if deviceEffects {
            candidates += DeviceEffect.allCases.map(Favourite.deviceEffect)
        }
        if livePatterns {
            candidates += SegmentEffect.Pattern.allCases.map(Favourite.livePattern)
        }
        return Array(candidates.filter { !isHidden($0.element) }.prefix(limit))
    }

    private func persist() {
        defaults.set(Array(hidden), forKey: Self.key)
    }
}
