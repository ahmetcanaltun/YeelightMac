//
//  LightPreview.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The light itself, drawn.
///
/// A thin line rather than a picture of a lamp: the panel needs to answer "what
/// is the light doing right now" at a glance, and the honest answer for a bar
/// with three addressable sections is three colours side by side.
///
/// The colours blend into each other rather than meeting at hard edges, because
/// that is what the hardware does — the sections share one diffuser, and a
/// stepped preview would make a smooth chase look like three blinking blocks.
struct LightPreview: View {

    /// One colour per section, in the same order they are sent to the device.
    /// A single colour draws the whole bar in it.
    let colors: [Color]

    /// 0...1. Dims the line and its glow together, so a light at 10% does not
    /// preview as brightly as one at 100%.
    var brightness: Double = 1

    /// The line itself. The glow is drawn from this.
    var height: CGFloat = 4

    /// Whether to draw the halo around the line.
    ///
    /// Off for the effect chips. A blur is the one thing here the GPU cannot
    /// composite, and eight chips redrawing one twenty times a second is the
    /// panel's largest cost by a wide margin — for a halo that, at chip height,
    /// is mostly wider than the strip it surrounds.
    var glow: Bool = true

    var body: some View {
        ZStack {
            // The unlit bar, so switching the light off leaves the shape in
            // place instead of collapsing the layout around it.
            Capsule().fill(Theme.Fill.plain)

            if !colors.isEmpty {
                if glow {
                    Capsule()
                        .fill(gradient)
                        .blur(radius: height * 1.5)
                        .opacity(0.7 * lit)
                }
                Capsule()
                    .fill(gradient)
                    .opacity(0.35 + 0.65 * lit)
            }
        }
        .frame(height: height)
        // Decorative: everything it shows is also stated in words by the
        // controls around it, and a VoiceOver user gains nothing from a shape.
        .accessibilityHidden(true)
    }

    private var lit: Double { min(1, max(0, brightness)) }

    /// Stops sit at the *centre* of each section, so the ends of the bar are
    /// the first and last colours flat rather than half a fade.
    private var gradient: LinearGradient {
        let count = Double(colors.count)
        return LinearGradient(
            stops: colors.enumerated().map { index, color in
                .init(color: color, location: (Double(index) + 0.5) / count)
            },
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

/// The light, drawn from whatever is actually driving it.
///
/// Order matters: the sections are the truth about what the light looks like
/// right now, and the device's own reported colour is a second-hand description
/// of a bar that may currently be three different colours.
struct LightLine: View {
    @ObservedObject var controller: LightController
    /// The frames of a running effect or screen match, which reach here
    /// without going through `controller.state`.
    @ObservedObject var frame: PreviewFrame

    var body: some View {
        LightPreview(colors: colors, brightness: brightness)
            // The light fades between colours — the protocol's own smooth
            // effect — while this drawing of it used to cut. A spring rather
            // than a fixed curve so a colour changed mid-fade carries on from
            // where the line actually is instead of jumping to catch up.
            //
            // Not while an effect or screen matching is streaming, though: those
            // publish a frame every 200 ms, so a 0.4 s spring restarted every
            // 200 ms never settles, and an unsettled animation redraws the line
            // and its blur — and lays out the whole panel — at the display's
            // full refresh rate. Measured at 45-50% CPU for as long as an
            // effect ran with the panel open.
            .animation(controller.ambient.isRunning ? nil : .spring(duration: 0.4, bounce: 0),
                       value: sections)
            .animation(.spring(duration: 0.4, bounce: 0), value: brightness)
            .animation(.spring(duration: 0.4, bounce: 0), value: controller.state.colorTemperature)
    }

    /// What the sections show: the live frame while something streams, the
    /// recorded state otherwise.
    private var sections: [Int] {
        controller.ambient.isRunning && !frame.colors.isEmpty
            ? frame.colors
            : controller.state.segmentColors
    }

    /// Which half of the light the line is drawing.
    ///
    /// Chosen first, and both the colour and the brightness taken from it: a
    /// bar with its ambilight switched off used to be drawn in the ambilight's
    /// cached section colours at the main light's brightness — a light that
    /// was not on, at a brightness that was not its own.
    private enum Endpoint { case background, main, unlit }

    private var endpoint: Endpoint {
        let state = controller.state
        if controller.hasBackgroundLight && state.backgroundIsOn { return .background }
        if state.isOn { return .main }
        return .unlit
    }

    /// Sections, frames and streamed colours all go to whichever endpoint
    /// carries colour on this device: the background on a light bar, the main
    /// light on a bulb.
    private var streamsToBackground: Bool {
        controller.device.colorMethod == .backgroundSetRGB
    }

    private var colors: [Color] {
        let state = controller.state
        switch endpoint {
        case .background:
            if streamsToBackground, !sections.isEmpty {
                return sections.map(Color.init(packedRGB:))
            }
            return [Color(packedRGB: state.backgroundRGB ?? 0xFFFFFF)]
        case .main, .unlit:
            if !streamsToBackground, !sections.isEmpty {
                return sections.map(Color.init(packedRGB:))
            }
            return [mainColour]
        }
    }

    /// The main light's own colour: a bulb's RGB while it is in colour mode,
    /// and otherwise its colour temperature drawn as the colour it is — the
    /// same conversion the Daylight section uses, so 2700 K reads as warm here
    /// too instead of as a white line.
    private var mainColour: Color {
        let state = controller.state
        if controller.mainSupportsColor, state.mainShowsColor, let rgb = state.rgb {
            return Color(packedRGB: rgb)
        }
        return Color(packedRGB: ColorConversion.rgb(kelvin: state.colorTemperature))
    }

    private var brightness: Double {
        switch endpoint {
        case .background: Double(controller.state.backgroundBrightness) / 100
        case .main: Double(controller.state.brightness) / 100
        case .unlit: 0
        }
    }
}

/// An effect, previewed at chip size.
///
/// The colours come from ``SegmentEffect/colors(zones:at:)`` — the same call the
/// device is driven with, at the same speed — so the preview cannot drift from
/// what the light will do. Representative colours picked by hand start lying
/// the first time a palette changes.
///
/// Animated by Core Animation, not by SwiftUI. A `TimelineView` per chip cost
/// a fifth to a half of a CPU core for as long as the Effects tab was open:
/// on macOS every SwiftUI update, however small, re-renders the whole hosting
/// window, and eight animated chips meant a dozen of those a second. Here the
/// frames are computed once per effect and handed to the render server as one
/// looping keyframe animation, so the app does no work per frame at all — and
/// a covered or minimised window costs nothing, because the render server does
/// not draw what nobody can see.
struct EffectPreview: View {

    let effect: SegmentEffect

    /// How many sections to draw. Matches the device where it is known, and
    /// falls back to three so an effect still previews as an animation rather
    /// than as one flat colour.
    var zones: Int = 3

    var height: CGFloat = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Capsule().fill(Theme.Fill.plain)
            // Not nothing under reduced motion: it asks for a gentler
            // equivalent, not for the information to be withheld. The chip
            // still shows the palette it would play in, it just holds still.
            EffectStrip(effect: effect, zones: zones, animated: !reduceMotion)
                .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// A gradient layer whose colours are animated by the render server.
private struct EffectStrip: NSViewRepresentable {
    let effect: SegmentEffect
    let zones: Int
    let animated: Bool

    func makeNSView(context: Context) -> StripView { StripView() }

    func updateNSView(_ view: StripView, context: Context) {
        view.show(effect, zones: zones, animated: animated)
    }

    final class StripView: NSView {
        private let gradient = CAGradientLayer()
        private var shown: (effect: SegmentEffect, zones: Int, animated: Bool)?

        /// Keyframes per second. The render server interpolates between them,
        /// so this sets how faithful fast patterns are, not how smooth they look.
        private static let keyframeRate = 15.0

        /// How long one loop lasts. A whole number of the pattern's periods, so
        /// cyclic patterns loop without a seam; the noise-driven ones (twinkle,
        /// fire) are not cyclic, and this is long enough that the jump back
        /// reads as one more flicker.
        private static let minimumLoop = 8.0

        /// A moment far enough into the cycle that every pattern has something
        /// to show. At zero a comet has not left the first section yet.
        private static let stillFrame = 1.5

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            CATransaction.commit()
        }

        func show(_ effect: SegmentEffect, zones: Int, animated: Bool) {
            if let shown, shown.effect == effect, shown.zones == zones, shown.animated == animated {
                return
            }
            shown = (effect, zones, animated)

            let count = max(1, zones)
            // Stops at the *centre* of each section, matching ``LightPreview``.
            // A gradient needs two stops, so a single section is drawn twice.
            let stops = max(2, count)
            gradient.locations = (0..<stops).map { NSNumber(value: (Double($0) + 0.5) / Double(stops)) }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            gradient.removeAllAnimations()

            guard animated else {
                gradient.colors = Self.frame(effect, zones: count, stops: stops, at: Self.stillFrame)
                return
            }

            let period = max(0.1, Double(effect.period.components.seconds)
                              + Double(effect.period.components.attoseconds) / 1e18)
            let loop = period * (Self.minimumLoop / period).rounded(.up)
            let frames = max(2, Int((loop * Self.keyframeRate).rounded()))
            // Start where the clock is, so a chip that is rebuilt (a knob moved)
            // carries on from the same point in the pattern as before.
            let start = Date().timeIntervalSinceReferenceDate
            let values = (0...frames).map { index in
                Self.frame(effect, zones: count, stops: stops,
                           at: start + loop * Double(index) / Double(frames))
            }

            let animation = CAKeyframeAnimation(keyPath: "colors")
            animation.values = values
            animation.duration = loop
            animation.repeatCount = .infinity
            animation.calculationMode = .linear
            animation.isRemovedOnCompletion = false
            gradient.colors = values[0]
            gradient.add(animation, forKey: "colors")
        }

        private static func frame(_ effect: SegmentEffect, zones: Int, stops: Int,
                                  at time: TimeInterval) -> [CGColor] {
            let colors = effect.colors(zones: zones, at: time).map(cgColor)
            return colors.count >= stops ? colors : Array(repeating: colors[0], count: stops)
        }

        /// sRGB, as ``Color/init(packedRGB:)`` is, for the same reason.
        private static func cgColor(_ rgb: Int) -> CGColor {
            CGColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                    green: CGFloat((rgb >> 8) & 0xFF) / 255,
                    blue: CGFloat(rgb & 0xFF) / 255,
                    alpha: 1)
        }
    }
}

extension Color {
    /// The packed `0xRRGGBB` integer the protocol speaks, as a colour.
    ///
    /// sRGB explicitly: the device is sent bytes, and letting SwiftUI interpret
    /// them in the display's own space would preview a different colour from
    /// the one the light shows.
    init(packedRGB rgb: Int) {
        self.init(.sRGB,
                  red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}
