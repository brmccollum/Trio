import AVFoundation
import CoreImage
#if canImport(UIKit)
import UIKit
private typealias ClipColor = UIColor
private typealias ClipFont = UIFont
#else
import AppKit
private typealias ClipColor = NSColor
private typealias ClipFont = NSFont
#endif

/// Makes a short slow-motion clip of the seconds around a finish, with the race clock
/// and the finish line drawn onto every frame, ready to save to Photos or send.
enum ClipExporter {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// - Parameters:
    ///   - center: the moment to centre on, in seconds into the race video.
    ///   - raceTimeAtZero: race time of the video's first frame.
    ///   - line: finish line ends in 0...1 picture coordinates (top-left origin), or nil for none.
    ///   - slowdown: 4 turns 240 fps footage into smooth 60 fps quarter-speed playback.
    static func export(source: URL, center: Double, before: Double = 2, after: Double = 2,
                       slowdown: Double = 4, raceTimeAtZero: Double,
                       line: (CGPoint, CGPoint)?, metadata: [AVMetadataItem] = [], to output: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("The race video has no picture.")
        }
        let duration = try await asset.load(.duration).seconds
        let (naturalSize, transform, nominalRate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)

        let start = max(0, center - before)
        let end = min(duration, center + after)
        guard end > start else { throw Failure("That moment is outside the video.") }

        let timescale: CMTimeScale = 240_000
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: timescale),
                                end: CMTime(seconds: end, preferredTimescale: timescale))
        let composition = AVMutableComposition()
        guard let clipTrack = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure("Could not set up the clip.")
        }
        try clipTrack.insertTimeRange(range, of: track, at: .zero)
        clipTrack.preferredTransform = transform
        clipTrack.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration),
                                 toDuration: CMTimeMultiplyByFloat64(range.duration, multiplier: slowdown))

        let upright = CGRect(origin: .zero, size: naturalSize).applying(transform).standardized.size
        let lineImage = line.map { neonLine(from: $0.0, to: $0.1, size: upright) }
        let font = ClipFont.monospacedDigitSystemFont(ofSize: max(24, upright.height * 0.04), weight: .bold)
        let caption = ClipFont.systemFont(ofSize: max(14, upright.height * 0.018), weight: .semibold)
        let speedNote = text("¼ speed · Dock Timer", font: caption, alpha: 0.8)

        let video = AVMutableVideoComposition(asset: composition) { request in
            let raceTime = raceTimeAtZero + start + request.compositionTime.seconds / slowdown
            var frame = request.sourceImage
            if let lineImage { frame = lineImage.composited(over: frame) }
            let clock = boxed(text(formatPrecise(raceTime), font: font, alpha: 1), padding: upright.height * 0.012)
            let margin = upright.height * 0.02
            frame = clock
                .transformed(by: CGAffineTransform(translationX: margin, y: upright.height - clock.extent.height - margin))
                .composited(over: frame)
            frame = speedNote
                .transformed(by: CGAffineTransform(translationX: margin, y: margin))
                .composited(over: frame)
            request.finish(with: frame.cropped(to: CGRect(origin: .zero, size: upright)), context: nil)
        }
        let outputRate = max(1, (Double(nominalRate) / slowdown).rounded())
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(outputRate))
        video.renderSize = upright

        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw Failure("This phone cannot export the clip.")
        }
        session.videoComposition = video
        session.outputURL = output
        session.outputFileType = .mov
        session.metadata = metadata
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { done.resume() }
        }
        guard session.status == .completed else {
            throw Failure(session.error?.localizedDescription ?? "The clip could not be saved.")
        }
    }

    private static func text(_ string: String, font: ClipFont, alpha: CGFloat) -> CIImage {
        let attributed = NSAttributedString(string: string, attributes: [
            .font: font,
            .foregroundColor: ClipColor.white.withAlphaComponent(alpha),
        ])
        let generator = CIFilter(name: "CIAttributedTextImageGenerator")!
        generator.setValue(attributed, forKey: "inputText")
        generator.setValue(1.0, forKey: "inputScaleFactor")
        return generator.outputImage ?? CIImage.empty()
    }

    /// Text on a dark rounded-off box, moved so the box starts at the origin.
    private static func boxed(_ text: CIImage, padding: CGFloat) -> CIImage {
        let box = text.extent.insetBy(dx: -padding, dy: -padding)
        let background = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.6)).cropped(to: box)
        return text.composited(over: background)
            .transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
    }

    /// The neon finish line as a transparent full-frame image (drawn once per clip).
    private static func neonLine(from a: CGPoint, to b: CGPoint, size: CGSize) -> CIImage {
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        // Picture coordinates run top-down; Core Graphics runs bottom-up.
        let p1 = CGPoint(x: a.x * size.width, y: (1 - a.y) * size.height)
        let p2 = CGPoint(x: b.x * size.width, y: (1 - b.y) * size.height)
        let pink = CGColor(red: 1, green: 0, blue: 0.486, alpha: 1)
        context.setLineCap(.round)
        context.setStrokeColor(pink)
        context.setLineWidth(max(3, size.height * 0.0032))
        // Glow pass, then a crisp core on top.
        context.setShadow(offset: .zero, blur: size.height * 0.01, color: pink)
        context.move(to: p1)
        context.addLine(to: p2)
        context.strokePath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.move(to: p1)
        context.addLine(to: p2)
        context.strokePath()
        guard let image = context.makeImage() else { return CIImage.empty() }
        return CIImage(cgImage: image)
    }
}

import Photos

enum PhotoSaver {
    /// Adds a video file to the camera roll. Asks only for add-only access; nothing in Photos is read.
    static func save(video url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ClipExporter.Failure("Dock Timer isn't allowed to add to Photos. Turn it on in Settings > Dock Timer > Photos.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    /// Adds a copy of a race video to Photos, dated when the race was, so it sits in the right place there
    /// and whatever backs up Photos (iCloud, Google Photos) picks it up.
    static func backUp(video url: URL, date: Date) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ClipExporter.Failure("Dock Timer isn't allowed to add to Photos. Turn it on in Settings > Dock Timer > Photos.")
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
            request.creationDate = date
        }
    }
}
