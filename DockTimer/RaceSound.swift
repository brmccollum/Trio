import AVFoundation

/// Every use of the phone's sound goes through here, and always in a way that shares it with other apps,
/// so a recording running in another app (Voice Memos on the dock) is not cut off by Dock Timer.
enum AudioShare {
    /// Before anything plays: without this the app's first sound or video would silence other apps.
    static func atLaunch() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
    }

    /// For the microphone (Listen for Go, voice notes, race sound). Set only when it is not already,
    /// because setting it again makes the phone rebuild its sound route.
    static func record() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord || session.mode != .measurement
            || !session.categoryOptions.contains(.mixWithOthers) {
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.mixWithOthers, .defaultToSpeaker])
        }
        try session.setActive(true)
    }

    /// For playing a sound. If the microphone set-up is in place it is left alone.
    static func play() {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setActive(true)
    }
}

/// Records the sound of a race into its own small file, beside the video rather than inside it,
/// so clips and shared videos stay silent unless the sound file is shared on purpose.
@MainActor
final class RaceSound {
    private var recorder: AVAudioRecorder?
    private var raceID: UUID?

    static func fileName(_ raceID: UUID) -> String { "\(raceID.uuidString)-race.m4a" }

    /// Begins recording for this race (does nothing if it already is). `started` gets the file name and
    /// the moment recording began, on the continuous clock.
    func start(raceID: UUID, started: @escaping (String, Double) -> Void) {
        guard self.raceID != raceID else { return }
        stop()
        self.raceID = raceID
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            Task { @MainActor in
                guard granted, self.raceID == raceID, self.recorder == nil else { return }
                let name = Self.fileName(raceID)
                do {
                    // The same set-up Listen for Go uses, so the two never fight over the microphone.
                    try AudioShare.record()
                    let recorder = try AVAudioRecorder(url: Store.soundURL(name), settings: [
                        AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44_100,
                        AVNumberOfChannelsKey: 1,
                        AVEncoderBitRateKey: 64_000,
                    ])
                    guard recorder.record() else { return }
                    self.recorder = recorder
                    started(name, Clock.continuous())
                } catch {
                    // No sound for this race; timing and video carry on.
                }
            }
        }
    }

    func stop() {
        recorder?.stop()
        recorder = nil
        raceID = nil
    }
}
