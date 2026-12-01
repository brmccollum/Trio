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
        /// Race time of the first frame, in seconds.
        let start: Double
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var frameRate: Double = 0
    /// Picture shape as seen upright (the sensor's landscape frame turned on its side).
    @Published private(set) var videoSize = CGSize(width: 1080, height: 1920)
    @Published private(set) var isRecording = false
    /// True from STOP until the movie file is closed.
    @Published private(set) var isSaving = false

    let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "DockTimer.camera", qos: .userInteractive)

    // Everything below is touched only on `queue`.
    private var configured = false
    private var rate: Double = 0
    private var uprightSize = CGSize(width: 1080, height: 1920)

    private final class Active {
        let raceID: UUID
        let raceStart: Double
        let file: String
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        var firstFrameRaceTime: Double?

        init(raceID: UUID, raceStart: Double, file: String, writer: AVAssetWriter, input: AVAssetWriterInput) {
            self.raceID = raceID
            self.raceStart = raceStart
            self.file = file
            self.writer = writer
            self.input = input
        }
    }
    private var active: Active?

    // MARK: Preview

    func startPreview() {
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

    func stopPreview() {
        queue.async {
            // Never cut a recording short just because the screen changed.
            guard self.active == nil, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func run() {
        if status != .ready { status = .starting }
        queue.async {
            if !self.configured {
                let result = self.configure()
                let rate = self.rate
                let size = self.uprightSize
                DispatchQueue.main.async {
                    self.status = result
                    self.frameRate = rate
                    self.videoSize = size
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

    /// Starts writing frames. `raceStart` is the race timer's continuous-clock start time.
    func startRecording(raceID: UUID, raceStart: Double) {
        isRecording = true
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
                // The default 1/600 s timescale is coarser than a 240 fps frame; keep every frame's true time.
                writer.movieTimeScale = 240_000
                var settings = self.output.recommendedVideoSettings(forVideoCodecType: .hevc, assetWriterOutputFileType: .mov)
                    ?? self.output.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
                    ?? [:]
                if settings[AVVideoCodecKey] == nil { settings[AVVideoCodecKey] = AVVideoCodecType.h264 }
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                input.expectsMediaDataInRealTime = true
                input.mediaTimeScale = 240_000
                // The sensor is landscape; the app is held upright.
                input.transform = CGAffineTransform(rotationAngle: .pi / 2)
                guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
                writer.add(input)
                guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                self.active = Active(raceID: raceID, raceStart: raceStart, file: file, writer: writer, input: input)
            } catch {
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.status = .failed("Could not start recording: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Closes the movie. Calls back on the main thread with the result, or nil if nothing was recorded.
    func stopRecording(completion: @escaping (Recording?) -> Void) {
        isRecording = false
        isSaving = true
        queue.async {
            guard let active = self.active else {
                DispatchQueue.main.async {
                    self.isSaving = false
                    completion(nil)
                }
                return
            }
            self.active = nil
            guard let start = active.firstFrameRaceTime else {
                active.writer.cancelWriting()
                Store.deleteVideo(active.file)
                DispatchQueue.main.async {
                    self.isSaving = false
                    completion(nil)
                }
                return
            }
            active.input.markAsFinished()
            active.writer.finishWriting {
                let ok = active.writer.status == .completed
                if ok {
                    // Race videos are large; keep them out of iCloud backups.
                    var url = Store.videoURL(active.file)
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try? url.setResourceValues(values)
                } else {
                    Store.deleteVideo(active.file)
                }
                DispatchQueue.main.async {
                    self.isSaving = false
                    completion(ok ? Recording(raceID: active.raceID, file: active.file, start: start) : nil)
                }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let active, active.writer.status == .writing else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if active.firstFrameRaceTime == nil {
            // The movie's time zero is this frame. Put it on the race clock via the touch timebase.
            active.writer.startSession(atSourceTime: pts)
            let hostClock = CMClockGetHostTimeClock()
            let hostTime = CMSyncConvertTime(pts, from: session.synchronizationClock ?? hostClock, to: hostClock)
            active.firstFrameRaceTime = Clock.continuousTime(forEventUptime: hostTime.seconds) - active.raceStart
        }
        if active.input.isReadyForMoreMediaData {
            active.input.append(sampleBuffer)
        }
    }
}

/// Live camera picture.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.previewLayer.session = session
        // Show the whole frame, so what you aim at is what gets recorded.
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}
