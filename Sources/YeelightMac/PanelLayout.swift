//
//  PanelLayout.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// Which copy of the panel a view is in.
///
/// The two are the same panel everywhere else, and this is the one place they
/// are allowed to differ: the popover is the thing you pull down for ten
/// seconds, the window is the one with room. So an arrangement trims the
/// popover and the window keeps showing everything — including the way back to
/// anything trimmed too far.
enum PanelSurface {
    case popover
    case window
}

private struct PanelSurfaceKey: EnvironmentKey {
    // A view that forgot to say is the full one, which fails towards showing
    // too much rather than towards a control nobody can find.
    static let defaultValue: PanelSurface = .window
}

extension EnvironmentValues {
    var panelSurface: PanelSurface {
        get { self[PanelSurfaceKey.self] }
        set { self[PanelSurfaceKey.self] = newValue }
    }
}

/// Something on the panel that can be turned off.
///
/// Three ranks, deliberately. A section is the obvious unit, but the panel does
/// not read as crowded because it has five sections — it reads as crowded
/// because most sections carry a row somebody never uses, and because a grid of
/// seven effects is offered to someone who runs one. Only offering whole
/// sections would mean keeping a colour temperature slider in order to keep the
/// three presets under it.
///
/// A struct rather than an enum because the last rank is not a fixed list: the
/// effects come from `DeviceEffect` and `SegmentEffect.Pattern`, and an enum
/// here would have to be kept in step with both by hand.
///
/// `id` is written to `UserDefaults`, so it is a stored format: change one and
/// that element comes back switched on.
struct PanelElement: Hashable {
    let id: String

    private init(_ id: String) { self.id = id }

    // Whole sections. Kept in step with `ControlSection` by the switch in the
    // extension below, which the compiler will not let go stale.
    static let mainLight = PanelElement("mainLight")
    static let ambilight = PanelElement("ambilight")
    static let segments = PanelElement("segments")
    static let presets = PanelElement("presets")
    static let sleepTimer = PanelElement("sleepTimer")
    static let effects = PanelElement("effects")
    static let screenMatch = PanelElement("screenMatch")
    static let daylight = PanelElement("daylight")

    // Parts of one.
    static let mainBrightness = PanelElement("mainLight.brightness")
    static let mainColorTemperature = PanelElement("mainLight.colorTemperature")
    static let mainTemperaturePresets = PanelElement("mainLight.temperaturePresets")
    static let mainColor = PanelElement("mainLight.color")
    static let segmentsHint = PanelElement("segments.hint")
    static let effectsLive = PanelElement("effects.live")
    static let effectsKnobs = PanelElement("effects.knobs")
    static let effectsOnTheLight = PanelElement("effects.onTheLight")

    // One effect out of a grid of them.
    static func deviceEffect(_ effect: DeviceEffect) -> PanelElement {
        PanelElement("effect.\(effect.rawValue)")
    }

    static func livePattern(_ pattern: SegmentEffect.Pattern) -> PanelElement {
        PanelElement("pattern.\(pattern.rawValue)")
    }
}

extension ControlSection {
    /// Written out rather than derived from `rawValue`, so adding a section is a
    /// compiler error here until it has been given an element too.
    var element: PanelElement {
        switch self {
        case .mainLight: .mainLight
        case .ambilight: .ambilight
        case .segments: .segments
        case .presets: .presets
        case .sleepTimer: .sleepTimer
        case .effects: .effects
        case .screenMatch: .screenMatch
        case .daylight: .daylight
        }
    }
}

/// What the user has turned off, and whether they are turning things off now.
///
/// This is not the settings page that was deleted. That one asked which sections
/// the popover showed *while the window showed all of them*, so the app could
/// disagree with itself about what it was. There is one panel now, and this is
/// edited on that panel rather than somewhere else — you close the Presets
/// section by pressing the eye next to Presets, which is the only place anyone
/// would look for it.
@MainActor
final class PanelLayout: ObservableObject {

    private static let key = "panel.hidden"

    /// The sleep timer ships hidden rather than deleted.
    ///
    /// It is a real feature and the device runs the countdown itself, so it
    /// survives quitting — it is just not one this user wants in the way. A
    /// default that can be switched back on in the same place it was switched
    /// off is a better answer than a case removed from an enum.
    private static let hiddenByDefault: Set<String> = [PanelElement.sleepTimer.id]

    @Published private(set) var hidden: Set<String>

    /// Whether the panel is currently showing its own controls for this.
    /// Deliberately not persisted: nobody wants to reopen the panel into a mode.
    @Published var isEditing = false

    /// Injectable only so the defaults-versus-empty distinction below can be
    /// tested; the app always uses the standard domain.
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Absent means never arranged, which is not the same as "arranged to
        // show everything" — that one has to survive as an empty set, or turning
        // the sleep timer on would not last past a relaunch.
        guard let stored = defaults.stringArray(forKey: Self.key) else {
            hidden = Self.hiddenByDefault
            return
        }
        hidden = Set(stored)
    }

    func isHidden(_ element: PanelElement) -> Bool {
        hidden.contains(element.id)
    }

    /// Whether this belongs on screen at all, which is the question every call
    /// site actually has.
    ///
    /// Three things decide it and only one of them is the stored arrangement:
    /// the window shows everything by definition, and while the popover is being
    /// arranged even a switched-off element has to be visible or there would be
    /// no way to switch it back on.
    func shows(_ element: PanelElement, on surface: PanelSurface) -> Bool {
        guard surface == .popover else { return true }
        return isEditing || !isHidden(element)
    }

    func toggle(_ element: PanelElement) {
        if hidden.contains(element.id) {
            hidden.remove(element.id)
        } else {
            hidden.insert(element.id)
        }
        persist()
    }

    /// The way back for someone who hid something and cannot find it. Reachable
    /// from the editing bar, which is the one place they are certain to be.
    func showEverything() {
        hidden = []
        persist()
    }

    var isShowingEverything: Bool { hidden.isEmpty }

    private func persist() {
        defaults.set(Array(hidden), forKey: Self.key)
    }
}

// MARK: - Marking something hideable

/// Wraps a view in the panel's arrangement: gone when it has been turned off,
/// and carrying its own switch while the panel is being arranged.
///
/// A modifier rather than a container so that marking something hideable is one
/// line at the call site and does not change the layout it sits in.
private struct Hideable: ViewModifier {
    let element: PanelElement

    @EnvironmentObject private var layout: PanelLayout
    @Environment(\.panelSurface) private var surface

    func body(content: Content) -> some View {
        if surface == .popover && layout.isEditing {
            HStack(alignment: .top, spacing: Theme.Space.small) {
                Button { layout.toggle(element) } label: {
                    Image(systemName: isHidden ? "eye.slash" : "eye")
                        .frame(width: 16)
                }
                .buttonStyle(PressableButtonStyle())
                .role(.caption, tint: isHidden ? .secondary : .accentColor)
                .accessibilityLabel(isHidden ? "Show this" : "Hide this")

                content
                    .opacity(isHidden ? 0.4 : 1)
                    // Otherwise arranging the panel drives the light: pressing a
                    // preset to see whether it should stay would apply it.
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.15), value: isHidden)
        } else if layout.shows(element, on: surface) {
            content
        }
    }

    private var isHidden: Bool { layout.isHidden(element) }
}

extension View {
    func hideable(_ element: PanelElement) -> some View {
        modifier(Hideable(element: element))
    }
}

/// The bar that says what is going on and how to stop.
///
/// A mode with no way out is a trap, and this one changes what every press in
/// the panel does — so the way out is on screen the whole time rather than back
/// under the gear it was started from.
struct PanelEditingBar: View {
    @EnvironmentObject private var layout: PanelLayout

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            Image(systemName: "eye.slash")
                .role(.caption, tint: .accentColor)
                .accessibilityHidden(true)

            Text("Turn off what you don't use").role(.caption)

            Spacer(minLength: 0)

            if !layout.isShowingEverything {
                Button("Show all") { layout.showEverything() }
                    .buttonStyle(PressableButtonStyle())
                    .role(.caption, tint: .accentColor)
            }

            Button("Done") { layout.isEditing = false }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, Theme.Space.large)
        .padding(.vertical, Theme.Space.small)
        .background(Theme.Fill.plain)
    }
}
