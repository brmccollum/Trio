import AVFoundation
import SwiftUI
import UIKit

/// The finish-line camera for video mode.
///
/// While video mode is showing, the preview runs. From START to STOP every frame is written to a
/// movie at the highest frame rate the phone offers (240 fps on most iPhones). Frame timestamps come
/// from the same clock as touch timestamps, so each tap can be matched to the exact frame on screen.
final class VideoRecorder: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Status: Equatable {
        case off, starting, ready, noPermission, noCamera
        case failed(String)
    }

    struct Recording {
        let raceID: UUID
        let file: String
        /// The first frame's time on the continuous clock (the same clock as the race start).
        let firstFrame: Double
    }

    /// What to keep of a recording for one race, once it is closed.
    struct Keep {
        let raceID: UUID
        /// The stretch to keep, on the continuous clock; nil keeps the whole recording.
        let range: ClosedRange<Double>?
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var frameRate: Double = 0
    /// Picture shape as seen upright (the sensor's landscape frame turned on its side).
    @Published private(set) var videoSize = CGSize(width: 1080, height: 1920)
    @Published private(set) var isRecording = false
    /// How wide the camera sees along the long side of the picture, in degrees (0 until known).
    @Published private(set) var fieldOfView: Double = 0
    private var formatFieldOfView: Double = 0
    /// Which way up the picture is shown and written: follows the screen, but never changes mid-recording.
    @Published private(set) var orientation: AVCaptureVideoOrientation = .portrait
    private var portraitSize = CGSize(width: 1080, height: 1920)
    /// True from STOP until the movie file is closed and cut down to the finishes.
    @Published private(set) var isSaving = false
    /// A new race can start filming while the last one is still being saved, so count them.
    private var saving = 0 {
        didSet { isSaving = saving > 0 }
    }

    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "DockTimer.camera", qos: .userInteractive)

    // Everything below is touched only on `queue`.
    private var configured = false
    private var rate: Double = 0
    private var uprightSize = CGSize(width: 1080, height: 1920)
    private var writeOrientation: AVCaptureVideoOrientation = .portrait

    /// Follows the screen turning (portrait or either landscape). Ignored while a race is being filmed.
    func setOrientation(_ new: AVCaptureVideoOrientation) {
        guard new != orientation, !isRecording else { return }
        orientation = new
        videoSize = Self.shape(portraitSize, new)
        queue.async { self.writeOrientation = new }
    }

    private static func shape(_ portrait: CGSize, _ orientation: AVCaptureVideoOrientation) -> CGSize {
        orientation == .portrait ? portrait : CGSize(width: portrait.height, height: portrait.width)
    }

    private final class Active {
        let raceID: UUID
        let file: String
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        var firstFrame: Double?

        init(raceID: UUID, file: String, writer: AVAssetWriter, input: AVAssetWriterInput) {
            self.raceID = raceID
            self.file = file
            self.writer = writer
            self.input = input
        }
    }
    private var active: Active?

    // MARK: Preview

    /// Simulator only (it has no camera): pretend to be ready and to film, so the screens can be tested.
    #if targetEnvironment(simulator)
    static let fake = ProcessInfo.processInfo.arguments.contains("-fakeCamera")
    #else
    static let fake = false
    #endif

    func startPreview() {
        if Self.fake {
            status = .ready
            frameRate = 240
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run()
        case .notDetermined:
            status = .starting
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { self.run() } else { self.status = .noPermission }
                }
            }
        default:
            status = .noPermission
        }
    }

    func stopPreview(completion: (() -> Void)? = nil) {
        queue.async {
            // Never cut a recording short just because the screen changed.
            if self.active == nil, self.session.isRunning { self.session.stopRunning() }
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    private func run() {
        if status != .ready { status = .starting }
        queue.async {
            if !self.configured {
                let result = self.configure()
                let rate = self.rate
                let size = self.uprightSize
                let view = self.formatFieldOfView
                DispatchQueue.main.async {
                    self.fieldOfView = view
                    self.status = result
                    self.frameRate = rate
                    self.portraitSize = size
                    self.videoSize = Self.shape(size, self.orientation)
                }
                guard result == .ready else { return }
            }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func configure() -> Status {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return .noCamera
        }
        guard let (format, rate) = Self.fastestFormat(of: device) else {
            return .failed("This camera has no usable video format.")
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { return .failed("The camera is busy.") }
            session.addInput(input)
            // Video only: the camera must never touch the phone's sound (another app may be recording).
            session.automaticallyConfiguresApplicationAudioSession = false

            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: CMFormatDescriptionGetMediaSubType(format.formatDescription),
            ]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { return .failed("The camera is busy.") }
            session.addOutput(output)
            if let connection = output.connection(with: .video), connection.isVideoStabilizationSupported {
                // Stabilisation crops and delays frames; the finish line wants neither.
                connection.preferredVideoStabilizationMode = .off
            }

            try device.lockForConfiguration()
            device.activeFormat = format
            let frame = CMTime(value: 1, timescale: CMTimeScale(rate))
            device.activeVideoMinFrameDuration = frame
            device.activeVideoMaxFrameDuration = frame
            device.unlockForConfiguration()
        } catch {
            return .failed(error.localizedDescription)
        }
        self.rate = rate
        formatFieldOfView = Double(format.videoFieldOfView)
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        uprightSize = CGSize(width: Int(dims.height), height: Int(dims.width))
        configured = true
        return .ready
    }

    /// Highest frame rate (capped at 240), then the largest picture up to 1080p.
    private static func fastestFormat(of device: AVCaptureDevice) -> (AVCaptureDevice.Format, Double)? {
        let eightBit: Set<FourCharCode> = [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        var best: (format: AVCaptureDevice.Format, rate: Double, width: Int32)?
        for format in device.formats {
            guard eightBit.contains(CMFormatDescriptionGetMediaSubType(format.formatDescription)) else { continue }
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard size.width <= 1920, size.height >= 720 else { continue }
            let rate = min(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0, 240)
            if let b = best, rate < b.rate || (rate == b.rate && size.width <= b.width) { continue }
            best = (format, rate, size.width)
        }
        return best.map { ($0.format, $0.rate) }
    }

    // MARK: Recording

    /// Starts writing frames for this race.
    /// `metadata` (Labs GPS and time tags) is written into the movie.
    func startRecording(raceID: UUID, metadata: [AVMetadataItem] = []) {
        isRecording = true
        if Self.fake { return }
        queue.async {
            guard self.configured, self.active == nil else {
                DispatchQueue.main.async { self.isRecording = false }
                return
            }
            let file = "\(raceID.uuidString).mov"
            let url = Store.videoURL(file)
            try? FileManager.default.removeItem(at: url)
            do {
                let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
                writer.metadata = metadata
                // The default 1/600 s timescale is coarser than a 240 fps frame; keep every frame's true time.
                writer.movieTimeScale = 240_000
                var settings = self.output.recommendedVideoSettings(forVideoCodecType: .hevc, assetWriterOutputFileType: .mov)
                    ?? self.output.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
                    ?? [:]
                if settings[AVVideoCodecKey] == nil { settings[AVVideoCodecKey] = AVVideoCodecType.h264 }
                // A cut can only begin on a key frame; one a second keeps cuts close to what was asked for.
                var compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
                compression[AVVideoMaxKeyFrameIntervalDurationKey] = 1.0
                settings[AVVideoCompressionPropertiesKey] = compression
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.expectsMediaDataInRealTime = true
                input.mediaTimeScale = 240_000
                // The sensor is landscape (as the phone lies with its charging port to the right);
                // turn the picture to the way the phone is held.
                switch self.writeOrientation {
                case .landscapeRight: input.transform = .identity
                case .landscapeLeft: input.transform = CGAffineTransform(rotationAngle: .pi)
                default: input.transform = CGAffineTransform(rotationAngle: .pi / 2)
                }
                guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
                writer.add(input)
                guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                self.active = Active(raceID: raceID, file: file, writer: writer, input: input)
            } catch {
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.status = .failed("Could not start recording: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Closes the movie, then cuts it down to what `keep` asks for (one video per race).
    /// Calls back on the main thread with a video for each race in `keep`, or with the whole recording
    /// when `keep` is empty, or with nothing if nothing was recorded.
    func stopRecording(keep: [Keep] = [], completion: @escaping ([Recording]) -> Void) {
        isRecording = false
        saving += 1
        let done: ([Recording]) -> Void = { recordings in
            DispatchQueue.main.async {
                self.saving -= 1
                completion(recordings)
            }
        }
        queue.async {
            guard let active = self.active else { return done([]) }
            self.active = nil
            guard let firstFrame = active.firstFrame else {
                active.writer.cancelWriting()
                Store.deleteVideo(active.file)
                return done([])
            }
            active.input.markAsFinished()
            active.writer.finishWriting {
                guard active.writer.status == .completed else {
                    Store.deleteVideo(active.file)
                    return done([])
                }
                // Race videos are large; keep them out of iCloud backups.
                var url = Store.videoURL(active.file)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? url.setResourceValues(values)
                let whole = Recording(raceID: active.raceID, file: active.file, firstFrame: firstFrame)
                // Below the camera's priority: the next race may already be filming.
                Task.detached(priority: .utility) {
                    done(await Self.cut(whole, keep: keep))
                }
            }
        }
    }

    /// One short video per race, from the whole recording. A race with nothing to cut to (no finishes),
    /// or whose cut failed, keeps the whole recording; it is deleted only when no race needs it.
    private static func cut(_ whole: Recording, keep: [Keep]) async -> [Recording] {
        guard !keep.isEmpty else { return [whole] }
        var results: [Recording] = []
        var wholeNeeded = false
        for item in keep {
            if let range = item.range {
                let file = "\(item.raceID.uuidString)-finish.mov"
                if let shift = await VideoTrim.cut(source: Store.videoURL(whole.file),
                                                   from: range.lowerBound - whole.firstFrame,
                                                   to: range.upperBound - whole.firstFrame,
                                                   output: Store.videoURL(file)) {
                    results.append(Recording(raceID: item.raceID, file: file, firstFrame: whole.firstFrame + shift))
                    continue
                }
            }
            wholeNeeded = true
            results.append(Recording(raceID: item.raceID, file: whole.file, firstFrame: whole.firstFrame))
        }
        if !wholeNeeded { Store.deleteVideo(whole.file) }
        return results
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let active, active.writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if active.firstFrame == nil {
            // The movie's time zero is this frame. Note it on the race clock's timebase via the touch clock.
            active.writer.startSession(atSourceTime: pts)
            let hostClock = CMClockGetHostTimeClock()
            let hostTime = CMSyncConvertTime(pts, from: session.synchronizationClock ?? hostClock, to: hostClock)
            active.firstFrame = Clock.continuousTime(forEventUptime: hostTime.seconds)
        }
        if active.input.isReadyForMoreMediaData {
            active.input.append(sampleBuffer)
        }
    }
}

/// Live camera picture.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    var orientation: AVCaptureVideoOrientation = .portrait

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var orientation: AVCaptureVideoOrientation = .portrait { didSet { turn() } }

        func turn() {
            guard let connection = previewLayer.connection, connection.isVideoOrientationSupported,
                  connection.videoOrientation != orientation else { return }
            connection.videoOrientation = orientation
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            turn()
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.previewLayer.session = session
        // Show the whole frame, so what you aim at is what gets recorded.
        view.previewLayer.videoGravity = .resizeAspect
        view.orientation = orientation
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.orientation = orientation
        view.turn()
    }
}
