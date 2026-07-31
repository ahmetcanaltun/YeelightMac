//
//  ControlSections.swift
//  YeelightMac
//

import SwiftUI

/// The independently showable blocks of light controls.
///
/// The main window shows all of them; the popover shows whichever subset the
/// user has kept. Order is fixed and comes from `allCases`, so a section can be
/// hidden but not moved — reordering was deliberately left out as more machinery
/// than the problem needs.
enum ControlSection: String, CaseIterable, Identifiable, Codable {
    case mainLight
    case ambilight
    case presets
    case sleepTimer
    case effects
    case screenMatch

    var id: String { rawValue }

    /// Shown in the settings list. A `LocalizedStringKey` rather than a `String`
    /// because `Text(String)` does not localize.
    var title: LocalizedStringKey {
        switch self {
        case .mainLight: "Display Light"
        case .ambilight: "Ambilight"
        case .presets: "Presets"
        case .sleepTimer: "Sleep Timer"
        case .effects: "Effects"
        case .screenMatch: "Screen Match"
        }
    }

    var icon: String {
        switch self {
        case .mainLight: "sun.max"
        case .ambilight: "light.panel"
        case .presets: "square.grid.2x2"
        case .sleepTimer: "moon.zzz"
        case .effects: "sparkles"
        case .screenMatch: "display"
        }
    }
}

/// Which sections the popover shows.
///
/// Only the popover is configurable. The window always shows everything, since
/// the whole point of having it is that there is room.
@MainActor
final class PopoverSettings: ObservableObject {

    private static let storageKey = "popover.hiddenSections"

    /// Hidden rather than visible, so a section added in a later version shows up
    /// by default instead of being invisible until the user goes looking for it.
    @Published private(set) var hidden: Set<ControlSection> {
        didSet { persist() }
    }

    init() {
        let raw = UserDefaults.standard.stringArray(forKey: Self.storageKey) ?? []
        hidden = Set(raw.compactMap(ControlSection.init(rawValue:)))
    }

    func isVisible(_ section: ControlSection) -> Bool { !hidden.contains(section) }

    func setVisible(_ visible: Bool, for section: ControlSection) {
        if visible { hidden.remove(section) } else { hidden.insert(section) }
    }

    /// A binding for a `Toggle` row, so the settings list stays declarative.
    func binding(for section: ControlSection) -> Binding<Bool> {
        Binding(get: { self.isVisible(section) },
                set: { self.setVisible($0, for: section) })
    }

    var visibleSections: Set<ControlSection> {
        Set(ControlSection.allCases).subtracting(hidden)
    }

    private func persist() {
        UserDefaults.standard.set(hidden.map(\.rawValue), forKey: Self.storageKey)
    }
}
