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
struct EffectPreview: View {

    let effect: SegmentEffect

    /// How many sections to draw. Matches the device where it is known, and
    /// falls back to three so an effect still previews as an animation rather
    /// than as one flat colour.
    var zones: Int = 3

    var height: CGFloat = 8

    /// Twenty frames a second: fast enough to read as motion, and unlike the
    /// display-linked default it does not put eight of these on a 120 Hz timer
    /// for a strip of pixels. The schedule stops on its own when the view goes
    /// off screen, which is what keeps a closed panel from animating.
    private static let frameRate = 1.0 / 20.0

    /// A frame far enough into the cycle that every pattern has something to
    /// show. At zero a comet has not left the first section yet, so the chip
    /// would preview as one lit block.
    private static let stillFrame: TimeInterval = 1.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            // Not nothing: reduced motion asks for a gentler equivalent, not for
            // the information to be withheld. The chip still shows the palette
            // it would play in, it just holds still — which also takes eight
            // twenty-a-second redraws off the panel.
            LightPreview(colors: colors(at: Date(timeIntervalSinceReferenceDate: Self.stillFrame)),
                         height: height,
                         glow: false)
        } else {
            TimelineView(.animation(minimumInterval: Self.frameRate)) { context in
                LightPreview(colors: colors(at: context.date), height: height, glow: false)
            }
        }
    }

    private func colors(at date: Date) -> [Color] {
        effect.colors(zones: zones, at: date.timeIntervalSinceReferenceDate)
            .map(Color.init(packedRGB:))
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
