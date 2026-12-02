//
//  VideoFormatOption.swift
//  A user-selectable capture mode: resolution plus frame rate. The camera may offer several
//  `AVCaptureDevice.Format`s (different pixel formats) for the same mode; the preview session
//  picks one when the mode is applied.
//

import AVFoundation

struct VideoFormatOption: Identifiable, Hashable, Sendable {
    let width: Int
    let height: Int
    /// Maximum frame rate, rounded (29.97 becomes 30).
    let fps: Int

    var id: String { "\(width)x\(height)@\(fps)" }

    /// Deliberately not localized: digits are rendered without grouping ("3840", not "3.840").
    var label: String { "\(width) × \(height) @ \(fps) fps" }

    /// The distinct modes `device` offers, highest resolution first, then highest frame rate.
    static func options(for device: AVCaptureDevice) -> [VideoFormatOption] {
        var seen = Set<VideoFormatOption>()
        for format in device.formats {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            for range in format.videoSupportedFrameRateRanges {
                seen.insert(VideoFormatOption(
                    width: Int(size.width), height: Int(size.height),
                    fps: Int(range.maxFrameRate.rounded())))
            }
        }
        return seen.sorted {
            ($0.width * $0.height, $0.fps) > ($1.width * $1.height, $1.fps)
        }
    }

    /// The mode `device` is currently running, or `nil` if it isn't one of its listed modes
    /// (e.g. a frame rate below the format's maximum, set by another app).
    static func current(of device: AVCaptureDevice) -> VideoFormatOption? {
        let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let seconds = device.activeVideoMinFrameDuration.seconds
        guard seconds > 0 else { return nil }
        let option = VideoFormatOption(
            width: Int(size.width), height: Int(size.height), fps: Int((1 / seconds).rounded()))
        return options(for: device).contains(option) ? option : nil
    }

    /// Switches `device` to this mode. Prefers a format with the same pixel format as the
    /// active one. Returns false if the device doesn't offer the mode or can't be locked.
    func apply(to device: AVCaptureDevice) -> Bool {
        let activeSubtype = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
        var best: (format: AVCaptureDevice.Format, range: AVFrameRateRange, sameSubtype: Bool)?
        for format in device.formats {
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard Int(size.width) == width, Int(size.height) == height,
                  let range = format.videoSupportedFrameRateRanges
                    .first(where: { Int($0.maxFrameRate.rounded()) == fps })
            else { continue }
            let same = CMFormatDescriptionGetMediaSubType(format.formatDescription) == activeSubtype
            if best == nil || (same && !best!.sameSubtype) { best = (format, range, same) }
        }
        guard let best else { return false }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.activeFormat = best.format
            // Use the range's own duration (1/29.97 s, not 1/30 s) so the value is always valid.
            device.activeVideoMinFrameDuration = best.range.minFrameDuration
            device.activeVideoMaxFrameDuration = best.range.minFrameDuration
            return true
        } catch {
            return false
        }
    }
}
