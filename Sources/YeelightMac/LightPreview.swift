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
