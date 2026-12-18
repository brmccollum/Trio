import AVFoundation
import Foundation

/// The starter phone's camera: always films the start line in one-second pieces and keeps only the
/// last few. When START is tapped it keeps the pieces from 2 s before to 5 s after and joins them into
/// one clip, so false starts and who got away well can be checked.
final class StartCam: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Status: Equatable { case off, starting, ready, noPermission, noCamera, failed(String) }

    struct Clip {
        let race: Int
        let url: URL
        /// Where in the clip the START was tapped, in seconds.
        let startAt: Double
    }

    static let before = 2.0
    static let after = 5.0
    private static let pieceLength = 1.0

    @Published private(set) var status: Status = .off
    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "DockTimer.startcam", qos: .userInitiated)

    // Only touched on `queue`.
    private struct Piece {
        let url: URL
        let firstFrame: Double // continuous clock
        var lastFrame: Double
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        var closed = false
    }
    private var configured = false
    private var pieces: [Piece] = []
    private var pending: [(race: Int, at: Double, done: (Clip?) -> Void)] = []
    private var size = CMVideoDimensions(width: 1920, height: 1080)

    private static var folder: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StartClips", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static var scratch: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("StartCamPieces", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Camera

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: run()
        case .notDetermined:
            status = .starting
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async { ok ? self.run() : (self.status = .noPermission) }
            }
        default: status = .noPermission
        }
    }

    func stop() {
        queue.async {
            self.session.stopRunning()
            for piece in self.pieces where !piece.closed { piece.writer.cancelWriting() }
            self.pieces.forEach { try? FileManager.default.removeItem(at: $0.url) }
            self.pieces = []
        }
        status = .off
    }

    private func run() {
        status = .starting
        queue.async {
            if !self.configured {
                let result = self.configure()
                DispatchQueue.main.async { self.status = result }
                guard result == .ready else { return }
            }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.status = .ready }
        }
    }

    /// 1080p at 60 frames a second: plenty for a start, and easy on the battery.
    private func configure() -> Status {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return .noCamera
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .hd1920x1080
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { return .failed("The camera is busy.") }
            session.addInput(input)
            // Video only: the camera must never touch the phone's sound (another app may be recording).
            session.automaticallyConfiguresApplicationAudioSession = false
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { return .failed("The camera is busy.") }
            session.addOutput(output)
            if let format = device.formats.first(where: { f in
                let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                return d.width == 1920 && d.height == 1080 && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
            }) {
                try device.lockForConfiguration()
                device.activeFormat = format
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 60)
                device.unlockForConfiguration()
                size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
        configured = true
        return .ready
    }

    // MARK: Starts

    /// Keeps 2 s before `touchUptime` to 5 s after; calls back on the main thread once the clip is joined.
    func markStart(race: Int, touchUptime: TimeInterval, done: @escaping (Clip?) -> Void) {
        let at = Clock.continuousTime(forEventUptime: touchUptime)
        queue.async { self.pending.append((race, at, done)) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostClock = CMClockGetHostTimeClock()
        let host = CMSyncConvertTime(pts, from: session.synchronizationClock ?? hostClock, to: hostClock).seconds
        let now = Clock.continuousTime(forEventUptime: host)

        // A new piece every second.
        if pieces.last.map({ $0.closed || now - $0.firstFrame >= Self.pieceLength }) ?? true {
            closeCurrentPiece()
            if let piece = newPiece(firstFrame: now, pts: pts) { pieces.append(piece) }
        }
        if var piece = pieces.last, !piece.closed, piece.input.isReadyForMoreMediaData {
            piece.input.append(sampleBuffer)
            piece.lastFrame = now
            pieces[pieces.count - 1] = piece
        }

        // Starts whose "after" part is filmed: join their clip.
        let ready = pending.filter { now >= $0.at + Self.after + 0.05 }
        pending.removeAll { now >= $0.at + Self.after + 0.05 }
        for start in ready { assemble(start) }

        // Forget pieces nothing needs any more.
        let keepFrom = min(now - Self.before - Self.pieceLength - 0.5, pending.map { $0.at - Self.before - 0.1 }.min() ?? .infinity)
        while let first = pieces.first, first.closed, first.lastFrame < keepFrom, !assembling.contains(first.url) {
            try? FileManager.default.removeItem(at: first.url)
            pieces.removeFirst()
        }
    }

    private var assembling = Set<URL>()

    private func newPiece(firstFrame: Double, pts: CMTime) -> Piece? {
        let url = Self.scratch.appendingPathComponent("\(UUID().uuidString).mov")
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        let settings = output.recommendedVideoSettings(forVideoCodecType: .hevc, assetWriterOutputFileType: .mov)
            ?? output.recommendedVideoSettingsForAssetWriter(writingTo: .mov) ?? [:]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: pts)
        return Piece(url: url, firstFrame: firstFrame, lastFrame: firstFrame, writer: writer, input: input)
    }

    private func closeCurrentPiece() {
        guard var piece = pieces.last, !piece.closed else { return }
        piece.closed = true
        piece.input.markAsFinished()
        piece.writer.finishWriting {}
        pieces[pieces.count - 1] = piece
    }

    private func assemble(_ start: (race: Int, at: Double, done: (Clip?) -> Void)) {
        let from = start.at - Self.before, to = start.at + Self.after
        let needed = pieces.filter { $0.lastFrame >= from && $0.firstFrame <= to }
        needed.forEach { assembling.insert($0.url) }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let output = Self.folder.appendingPathComponent("Race \(start.race) start \(stamp).mov".replacingOccurrences(of: ":", with: ""))
        // Give the last piece's writer a moment to finish its file.
        queue.asyncAfter(deadline: .now() + 0.6) {
            let parts = needed.map { (url: $0.url, firstFrame: $0.firstFrame) }
            let urls = needed.map(\.url)
            Task {
                let clip = try? await Self.join(parts, from: from, to: to, at: start.at, output: output)
                self.queue.async { urls.forEach { self.assembling.remove($0) } }
                DispatchQueue.main.async {
                    start.done(clip.map { Clip(race: start.race, url: output, startAt: $0) })
                }
            }
        }
    }

    /// Joins pieces (each with its first frame on the continuous clock) and cuts `from...to` out of them,
    /// without re-encoding. Returns where `at` falls in the result, in seconds.
    static func join(_ parts: [(url: URL, firstFrame: Double)], from: Double, to: Double, at: Double,
                     output: URL) async throws -> Double {
        guard let first = parts.first else { throw CocoaError(.fileReadNoSuchFile) }
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Each piece goes in at its own place in time, measured from the first piece.
        for part in parts {
            let asset = AVURLAsset(url: part.url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let duration = try await asset.load(.duration)
            track.preferredTransform = try await source.load(.preferredTransform)
            let place = CMTime(seconds: part.firstFrame - first.firstFrame, preferredTimescale: 600_000)
            try? track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source,
                                       at: max(place, track.timeRange.end))
        }
        let cutStart = max(0, from - first.firstFrame)
        let cutEnd = min(track.timeRange.end.seconds, to - first.firstFrame)
        guard cutEnd > cutStart,
              let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try? FileManager.default.removeItem(at: output)
        session.outputURL = output
        session.outputFileType = .mov
        session.timeRange = CMTimeRange(start: CMTime(seconds: cutStart, preferredTimescale: 600_000),
                                        end: CMTime(seconds: cutEnd, preferredTimescale: 600_000))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { done.resume() }
        }
        guard session.status == .completed else { throw session.error ?? CocoaError(.fileWriteUnknown) }
        return at - first.firstFrame - cutStart
    }
}

// All of StartCam's state is only touched on its own queue.
extension StartCam: @unchecked Sendable {}
