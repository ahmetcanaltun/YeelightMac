//
//  Theme.swift
//  YeelightMac
//

import SwiftUI

/// The app's one visual vocabulary.
///
/// Deliberately thin. macOS already names most of what a design system usually
/// invents: `.callout` and `.caption` scale with the user's text size,
/// `.secondary` and `.quaternary` follow the appearance and vibrancy of
/// whatever they sit on, and `GroupBox` and `.controlSize` carry the platform's
/// own metrics. A token that duplicates one of those is a worse version of it,
/// so the rule is **semantic first, token only where the platform names
/// nothing**.
///
/// What the platform does not name is how far apart *this* app puts things, how
/// round its corners are, and the two flat fills it uses instead of cards. That
/// is all that lives here.
enum Theme {

    /// The step sizes. Every gap on screen is one of these four, plus the
    /// popover's and the cards' own fine metrics where they follow the
    /// approved design.
    ///
    /// Before this there were fourteen different paddings, most of them one or
    /// two points apart — differences nobody sees but every new view has to
    /// guess at.
    enum Space {
        /// Inside a chip, between an icon and its word.
        static let tight: CGFloat = 4
        /// Between the lines of one control.
        static let small: CGFloat = 8
        /// Between sibling controls.
        static let medium: CGFloat = 12
        /// A page's own margin.
        static let large: CGFloat = 16
    }

    /// Corner radii, one per size of thing.
    ///
    /// Concentric on purpose: Liquid Glass reads as one material because every
    /// corner inside a container is the container's corner minus the padding
    /// between them. The popover's 12pt margin inside the system's own window
    /// corner is what makes `group` 14 rather than a rounder-looking number.
    enum Radius {
        /// Swatches, the segment chips, the colour pad's inner edge.
        static let small: CGFloat = 5
        /// A card inside a group, a preview strip.
        static let medium: CGFloat = 8
        /// The device glyph's tile, the colour pad.
        static let large: CGFloat = 11
        /// A glass group: the sliders, the ambilight row, a window card.
        static let group: CGFloat = 14
    }

    /// The one colour that means "on".
    ///
    /// Warm amber, because what it marks is a light being lit — the power
    /// button, the selected favourite, the active mode — and a blue "on" for a
    /// lamp reads as the wrong thing glowing. Also the app's `AccentColor` in
    /// the asset catalogue (same components), so the sidebar selection,
    /// switches and segmented controls follow it without a `.tint` that would
    /// also fill every glass button.
    static let amber = Color(red: 0.97, green: 0.64, blue: 0.20)

    /// The two flat fills.
    ///
    /// Controls are glass (`glassEffect`, `.buttonStyle(.glass)`), which brings
    /// its own fill, rim and vibrancy. These are for everything that must *not*
    /// be glass: content — the unlit bar, a capability list, a preview strip's
    /// empty track — and the window's cards, which hold glass controls and
    /// would smear them if they were glass too (see `flatCard`). `Color.primary` at a low opacity rather than `.quaternary`, so
    /// they invert with the appearance without being lightened a second time
    /// by the vibrancy behind them.
    enum Fill {
        /// A grouped block: capability lists, the unlit light line.
        static let plain = Color.primary.opacity(0.06)
        /// The same block, raised — an unset segment, a selected swatch.
        static let strong = Color.primary.opacity(0.12)
    }

    /// The one hairline.
    ///
    /// There were three opacities doing this job — a swatch at 0.3, a preview
    /// and a segment at 0.2 — which is three answers to one question. Derived
    /// from `.primary` for the same reason as ``Fill``: a hardcoded grey would
    /// not invert with the appearance, and a *tinted* near-black picks up the
    /// colour underneath and reads as dirt along the edge.
    ///
    /// This is for edges that only give a shape its boundary. A border that says
    /// something — selected, focused — is a colour, not this.
    enum Stroke {
        static let hairline = Color.primary.opacity(0.2)
    }

    /// The five things text is ever doing in this app.
    ///
    /// Named for the job rather than the size, so a view asks for "a caption"
    /// and cannot invent an eleventh point size on the way.
    enum Role {
        /// The name of a panel or a page.
        case title
        /// The small heading above a group of controls. See ``SectionLabel``.
        case label
        /// Ordinary control text.
        case body
        /// The explanatory second line under a control.
        case caption
        /// Something the device said: model names, method lists, log lines.
        case data
    }
}

private struct RoleModifier: ViewModifier {
    let role: Theme.Role
    let tint: Color?

    func body(content: Content) -> some View {
        content
            .font(font)
            .tracking(tracking)
            .foregroundStyle(tint ?? defaultTint)
    }

    /// Letter spacing is a function of size, never one value for everything.
    ///
    /// Only the label role needs it, and for two reasons at once: it is the
    /// smallest type in the app, and it is the only role always set in capitals.
    /// Capitals are drawn to sit beside lowercase letters, so a line of them at
    /// caption size runs together without a little air.
    private var tracking: CGFloat {
        role == .label ? 0.5 : 0
    }

    private var font: Font {
        switch role {
        case .title: .headline
        case .label: .caption2.weight(.semibold)
        case .body: .callout
        case .caption: .caption
        case .data: .system(.caption, design: .monospaced)
        }
    }

    private var defaultTint: Color {
        switch role {
        case .title, .body: .primary
        case .label, .caption, .data: .secondary
        }
    }
}

extension View {
    /// Applies a type role.
    ///
    /// The colour is part of the role — a caption is secondary by definition —
    /// so `tint` is how a call site overrides it. It has to be a parameter
    /// rather than a `.foregroundStyle` afterwards: SwiftUI resolves the
    /// modifier *closest* to the text, and this one is always closer.
    func role(_ role: Theme.Role, tint: Color? = nil) -> some View {
        modifier(RoleModifier(role: role, tint: tint))
    }
}

/// The heading above a group of controls, with room for a status on the right.
///
/// There were four of these written out by hand, each with its own point size
/// and weight. The accessory slot is what stopped them being shared: every one
/// carries something different on the trailing edge — a switch, a countdown, a
/// "running" badge — and only one of them carried nothing.
///
/// The text is *not* uppercased here. The keys are already capitals and so are
/// their translations, because `textCase(.uppercase)` uppercases without a
/// locale: it would turn Turkish "i" into "I" instead of "İ".
struct SectionLabel<Accessory: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            Text(title)
                .role(.label)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            accessory()
        }
    }
}

extension SectionLabel where Accessory == EmptyView {
    init(_ title: LocalizedStringKey) {
        self.init(title: title, accessory: { EmptyView() })
    }
}
