//
//  ControlSections.swift
//  YeelightMac
//

import SwiftUI

/// The independently showable blocks of light controls.
///
/// Order is fixed and comes from `allCases`, so a section belongs to a tab but
/// cannot be moved within it — reordering was deliberately left out as more
/// machinery than the problem needs.
enum ControlSection: String, CaseIterable, Identifiable, Codable {
    case mainLight
    case ambilight
    case segments
    case presets
    case sleepTimer
    case effects
    case screenMatch
    case daylight

    var id: String { rawValue }

    /// A `LocalizedStringKey` rather than a `String` because `Text(String)` does
    /// not localize.
    var title: LocalizedStringKey {
        switch self {
        case .mainLight: "Display Light"
        case .ambilight: "Ambilight"
        case .segments: "Sections"
        case .presets: "Presets"
        case .sleepTimer: "Sleep Timer"
        case .effects: "Effects"
        case .screenMatch: "Screen Match"
        case .daylight: "Daylight"
        }
    }

    var icon: String {
        switch self {
        case .mainLight: "sun.max"
        case .ambilight: "light.panel"
        case .segments: "rectangle.split.3x1"
        case .presets: "square.grid.2x2"
        case .sleepTimer: "moon.zzz"
        case .effects: "sparkles"
        case .screenMatch: "display"
        case .daylight: "sun.horizon"
        }
    }
}

/// The panel's two tabs.
///
/// Two, because there are two questions a person opens this app with: what the
/// light should be, and what it should be doing. Everything else — devices, the
/// log, preferences — is a place you go once and leave, which is why it lives
/// behind the gear instead of taking a permanent slot.
///
/// This replaces the old arrangement, where the same controls were split five
/// ways in a window and filtered again by a separate setting for the popover.
/// One surface cannot disagree with itself.
enum PanelTab: String, CaseIterable, Identifiable {
    case light
    case effects

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .light: "Light"
        case .effects: "Effects"
        }
    }

    /// Which blocks this tab shows. Capability filtering happens after this, in
    /// ``LightControls`` — a section the device cannot do is hidden either way.
    var sections: Set<ControlSection> {
        switch self {
        case .light: [.mainLight, .ambilight, .segments, .presets, .sleepTimer]
        case .effects: [.screenMatch, .daylight, .effects]
        }
    }
}
