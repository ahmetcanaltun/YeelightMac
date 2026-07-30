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

/// What the screen currently looks like, reduced to one colour a light can show.
struct ScreenColor: Equatable, Sendable {
    /// Packed `0xRRGGBB`, with the screen's luminance already folded in — see
    /// ``ScreenSampler`` for why brightness is not carried separately.
    var rgb: Int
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
    static let saturationBoost = 1.6

    /// Never send pure black: the device reads it as "off" rather than as a
    /// colour, and a dark scene should dim the light, not extinguish it.
    static let minimumLevel = 0.04

    /// sRGB byte -> linear. 256 entries beats calling `pow` a few thousand
    /// times a frame.
    static let linearFromByte: [Double] = (0..<256).map { byte in
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// Linear mean -> the packed colour to send, saturation boosted and
    /// luminance folded in.
    static func pack(_ mean: (r: Double, g: Double, b: Double)) -> Int {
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
        let gain = level / peak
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

    /// Running average, in linear light. Only touched on `queue`.
    private var averaged: (r: Double, g: Double, b: Double)?

    /// Starts capturing and yields a colour per captured frame.
    ///
    /// - Parameter interval: how often to sample. Callers that cannot send
    ///   quickly should sample slowly rather than throttle afterwards — a frame
    ///   that is never used still costs a capture.
    func start(interval: Duration) async throws -> AsyncStream<ScreenColor> {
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
        queue.async { self.averaged = nil }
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
              let mean = linearMean(of: pixels) else { return }

        // Weighting each frame in rather than replacing keeps a scene cut from
        // snapping the whole room to a new colour.
        let blended: (r: Double, g: Double, b: Double)
        if let previous = averaged {
            blended = (previous.r + (mean.r - previous.r) * smoothing,
                       previous.g + (mean.g - previous.g) * smoothing,
                       previous.b + (mean.b - previous.b) * smoothing)
        } else {
            blended = mean
        }
        averaged = blended

        continuation?.yield(ScreenColor(rgb: ScreenColorMath.pack(blended)))
    }

    private func isComplete(_ buffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
                buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete
    }

    private func linearMean(of pixels: CVPixelBuffer) -> (r: Double, g: Double, b: Double)? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let width = CVPixelBufferGetWidth(pixels)
        let height = CVPixelBufferGetHeight(pixels)
        guard width > 0, height > 0 else { return nil }

        let stride = CVPixelBufferGetBytesPerRow(pixels)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let table = ScreenColorMath.linearFromByte

        var red = 0.0, green = 0.0, blue = 0.0
        for y in 0..<height {
            let row = bytes + y * stride
            for x in 0..<width {
                let pixel = row + x * 4          // BGRA
                blue += table[Int(pixel[0])]
                green += table[Int(pixel[1])]
                red += table[Int(pixel[2])]
            }
        }

        let count = Double(width * height)
        return (red / count, green / count, blue / count)
    }

}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
