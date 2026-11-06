//
//  ScreenSampler.swift
//  YeelightMac
//

import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import os.log

private let logger = Logger(subsystem: "com.ahmetaltun.yeelightmac", category: "ScreenSampler")

/// What the screen currently looks like, reduced to colours a light can show.
struct ScreenColor: Equatable, Sendable {
    /// Packed `0xRRGGBB` for the whole screen, with the screen's luminance
    /// already folded in — see ``ScreenSampler`` for why brightness is not
    /// carried separately.
    var rgb: Int

    /// The same thing per vertical slice, left to right, for lights whose
    /// backlight is addressable in sections. Empty when zones were not asked for.
    var zones: [Int] = []
}

enum ScreenSamplerError: LocalizedError {
    case permissionDenied
    case noDisplay
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            String(localized: "YeelightMac needs Screen Recording permission to match your screen.")
        case .noDisplay:
            String(localized: "No display available to capture.")
        case .captureFailed(let reason):
            reason
        }
    }
}

/// The colour pipeline, separated from the capture stack so it can be tested
/// without Screen Recording permission or a display.
enum ScreenColorMath {

    /// How strongly the average is pushed away from grey. Screen averages are
    /// naturally desaturated; without this the light is nearly always white.
    /// Default for the user-adjustable slider in Settings — see `AppSettings`.
    static let saturationBoost = 1.6
    static let saturationRange: ClosedRange<Double> = 1.0...3.0

    /// Never send pure black: the device reads it as "off" rather than as a
    /// colour, and a dark scene should dim the light, not extinguish it.
    static let minimumLevel = 0.04

    /// Bends the brightness curve `pack` sends. Below 1 lifts mid-tones — the
    /// point of the slider, since most desktops average out dim and grey — above
    /// 1 adds contrast. 1 is the identity and matches the behaviour before this
    /// existed.
    static let gammaRange: ClosedRange<Double> = 0.4...2.5

    /// sRGB byte -> linear. 256 entries beats calling `pow` a few thousand
    /// times a frame.
    static let linearFromByte: [Double] = (0..<256).map { byte in
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// Linear mean -> the packed colour to send, saturation boosted, brightness
    /// curved and luminance folded in.
    ///
    /// - Parameters:
    ///   - saturationBoost: how strongly to pull the average away from grey.
    ///   - gamma: exponent applied to the brightness this sends. 1 leaves it
    ///     unchanged; below 1 lifts dim scenes, above 1 adds contrast.
    static func pack(_ mean: (r: Double, g: Double, b: Double),
                     saturationBoost: Double = Self.saturationBoost,
                     gamma: Double = 1) -> Int {
        var red = encode(mean.r)
        var green = encode(mean.g)
        var blue = encode(mean.b)

        let peak = max(red, green, blue)
        let trough = min(red, green, blue)
        guard peak > 0 else { return 0 }

        // Pull each channel away from the grey axis, then restore the original
        // peak so the boost changes the hue's purity and not its luminance.
        let saturation = (peak - trough) / peak
        if saturation > 0 {
            let target = min(1, saturation * saturationBoost)
            let scale = target / saturation
            red = peak - (peak - red) * scale
            green = peak - (peak - green) * scale
            blue = peak - (peak - blue) * scale
        }

        let level = max(minimumLevel, peak)
        let curved = gamma == 1 ? level : pow(level, gamma)
        let gain = curved / peak
        return (byte(red * gain) << 16) | (byte(green * gain) << 8) | byte(blue * gain)
    }

    /// Linear -> sRGB, the inverse of ``linearFromByte``.
    static func encode(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped <= 0.0031308 ? clamped * 12.92 : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }

    static func byte(_ value: Double) -> Int {
        Int((min(max(value, 0), 1) * 255).rounded())
    }
}

/// Averages the screen down to a single colour.
///
/// The capture is configured at roughly 64 pixels wide, so the window server
/// does the downscale on the GPU and averaging costs a couple of thousand
/// pixels of arithmetic per frame instead of several million. The aspect ratio
/// is matched to the display on purpose: ScreenCaptureKit letterboxes content
/// that does not fit, and black bars would drag every average toward black.
///
/// Two things make the result look like an ambilight rather than mud:
///
/// - Averaging happens in **linear light**. Averaging gamma-encoded values
///   directly makes a bright scene read as murky grey.
/// - Luminance is folded into the RGB value rather than sent as a separate
///   brightness command. It halves the command count, which matters enormously
///   on the devices that have no music mode and only 60 commands a minute, and
///   it leaves the light's own brightness slider working as a master gain.
final class ScreenSampler: NSObject, @unchecked Sendable {

    /// Weight of each new frame in the running average. Low enough that a
    /// single flash or a cut between scenes does not make the room jump.
    private let smoothing = 0.25

    private var stream: SCStream?
    private var continuation: AsyncStream<ScreenColor>.Continuation?
    private let queue = DispatchQueue(label: "com.ahmetaltun.yeelightmac.screen-sampler")

    /// Running averages, in linear light. Only touched on `queue`.
    private var averaged: (r: Double, g: Double, b: Double)?
    private var averagedZones: [(r: Double, g: Double, b: Double)] = []

    /// How many vertical slices to report. Only touched on `queue`.
    private var zoneCount = 0

    /// Fraction of the screen, measured from the top, that is averaged.
    ///
    /// A monitor light bar sits above the screen and throws its light on the
    /// wall behind the top edge, so matching the whole screen — including a dock
    /// and a desktop the bar is nowhere near — reads as wrong. Only touched on
    /// `queue`.
    private var topFraction = 1.0

    /// The user's taste, as set on the Settings page. Only touched on `queue`;
    /// see ``ScreenColorMath/pack(_:saturationBoost:gamma:)``.
    private var saturationBoost = ScreenColorMath.saturationBoost
    private var gamma = 1.0

    /// Changes how frames are packed, from the next frame on.
    ///
    /// Separate from ``start(interval:zones:topFraction:)`` so a slider moved
    /// while the light is following the screen shows up on the wall at once,
    /// rather than on the next start — taste is only judgeable live.
    func setTaste(saturationBoost: Double, gamma: Double) {
        let saturationRange = ScreenColorMath.saturationRange
        let gammaRange = ScreenColorMath.gammaRange
        let boost = min(max(saturationBoost, saturationRange.lowerBound), saturationRange.upperBound)
        let curve = min(max(gamma, gammaRange.lowerBound), gammaRange.upperBound)
        queue.async {
            self.saturationBoost = boost
            self.gamma = curve
        }
    }

    /// Starts capturing and yields a colour per captured frame.
    ///
    /// - Parameters:
    ///   - interval: how often to sample. Callers that cannot send quickly
    ///     should sample slowly rather than throttle afterwards — a frame that
    ///     is never used still costs a capture.
    ///   - zones: how many vertical slices to report alongside the overall
    ///     colour. Zero for devices that can only show one colour.
    ///   - topFraction: how much of the screen, from the top, to average. Use
    ///     less than the whole for a light mounted above the display.
    ///
    /// Colour taste is not a parameter: it is set with
    /// ``setTaste(saturationBoost:gamma:)`` and outlives a run.
    func start(interval: Duration, zones: Int = 0,
               topFraction: Double = 1) async throws -> AsyncStream<ScreenColor> {
        stop()

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
        } catch {
            // TCC denial arrives as a stream error rather than anything typed.
            if (error as NSError).domain == SCStreamErrorDomain {
                throw ScreenSamplerError.permissionDenied
            }
            throw ScreenSamplerError.captureFailed(error.localizedDescription)
        }

        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first else {
            throw ScreenSamplerError.noDisplay
        }

        queue.async {
            self.zoneCount = max(0, zones)
            self.topFraction = min(max(topFraction, 0.05), 1)
        }

        let configuration = SCStreamConfiguration()
        // Match the display's shape so nothing is letterboxed into the average.
        let width = 64
        let height = max(2, Int((Double(width) * Double(display.height) / Double(display.width))
            .rounded()) & ~1)
        configuration.width = width
        configuration.height = height
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.queueDepth = 3
        configuration.minimumFrameInterval = CMTime(
            seconds: interval.seconds, preferredTimescale: 600)

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)

        let (colors, continuation) = AsyncStream<ScreenColor>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        self.continuation = continuation
        self.stream = stream

        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
        } catch {
            self.stream = nil
            continuation.finish()
            self.continuation = nil
            if (error as NSError).domain == SCStreamErrorDomain,
               (error as NSError).code == -3801 {
                throw ScreenSamplerError.permissionDenied
            }
            throw ScreenSamplerError.captureFailed(error.localizedDescription)
        }

        logger.debug("Sampling display \(display.displayID) at \(width)x\(height)")
        return colors
    }

    func stop() {
        continuation?.finish()
        continuation = nil

        guard let stream else { return }
        self.stream = nil
        Task { try? await stream.stopCapture() }
        queue.async {
            self.averaged = nil
            self.averagedZones = []
        }
    }

    deinit {
        stream?.stopCapture(completionHandler: { _ in })
    }
}

// MARK: - Frame handling

extension ScreenSampler: SCStreamOutput {

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // Only `.complete` frames carry a surface worth reading. A still screen
        // produces `.idle` frames and an occluded one produces `.blank`; taken
        // at face value they would drop the light to black every time nothing
        // on screen moved.
        guard type == .screen,
              buffer.isValid,
              isComplete(buffer),
              let pixels = CMSampleBufferGetImageBuffer(buffer),
              let frame = linearMeans(of: pixels, zones: zoneCount,
                                      topFraction: topFraction) else { return }

        // Weighting each frame in rather than replacing keeps a scene cut from
        // snapping the whole room to a new colour.
        let blended = blend(frame.overall, into: averaged)
        averaged = blended

        if averagedZones.count != frame.zones.count {
            averagedZones = frame.zones
        } else {
            averagedZones = zip(averagedZones, frame.zones).map { blend($1, into: $0) }
        }

        continuation?.yield(ScreenColor(
            rgb: ScreenColorMath.pack(blended, saturationBoost: saturationBoost, gamma: gamma),
            zones: averagedZones.map {
                ScreenColorMath.pack($0, saturationBoost: saturationBoost, gamma: gamma)
            }))
    }

    private func blend(_ new: (r: Double, g: Double, b: Double),
                       into previous: (r: Double, g: Double, b: Double)?) -> (r: Double, g: Double, b: Double) {
        guard let previous else { return new }
        return (previous.r + (new.r - previous.r) * smoothing,
                previous.g + (new.g - previous.g) * smoothing,
                previous.b + (new.b - previous.b) * smoothing)
    }

    private func isComplete(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    /// Mean colour of the frame, and of each vertical slice, in linear light.
    ///
    /// Both come out of one pass: the zones are accumulated as the pixels are
    /// walked and the overall mean is their sum, so asking for slices costs
    /// nothing beyond a few adds.
    private func linearMeans(of pixels: CVPixelBuffer, zones: Int, topFraction: Double)
    -> (overall: (r: Double, g: Double, b: Double), zones: [(r: Double, g: Double, b: Double)])? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard width > 0, height > 0 else { return nil }

        let stride = CVPixelBufferGetBytesPerRow(pixels)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let table = ScreenColorMath.linearFromByte

        let slices = max(1, min(zones, width))
        var sums = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: slices)
        var counts = [Int](repeating: 0, count: slices)

        // Row 0 is the top of the display, so the band nearest the light bar is
        // simply the first rows.
        let sampledRows = max(1, Int((Double(height) * topFraction).rounded()))

        for y in 0..<sampledRows {
            let row = bytes + y * stride
            for x in 0..<width {
                let pixel = row + x * 4          // BGRA
                let slice = x * slices / width
                sums[slice].b += table[Int(pixel[0])]
                sums[slice].g += table[Int(pixel[1])]
                sums[slice].r += table[Int(pixel[2])]
                counts[slice] += 1
            }
        }

        let total = Double(max(1, width * sampledRows))
        let overall = (sums.reduce(0) { $0 + $1.r } / total,
                       sums.reduce(0) { $0 + $1.g } / total,
                       sums.reduce(0) { $0 + $1.b } / total)

        guard zones > 0 else { return (overall, []) }

        let perZone = (0..<slices).map { index -> (r: Double, g: Double, b: Double) in
            let n = Double(max(1, counts[index]))
            return (sums[index].r / n, sums[index].g / n, sums[index].b / n)
        }
        return (overall, perZone)
    }

}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
