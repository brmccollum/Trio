import AVFoundation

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
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playAndRecord, mode: .measurement,
                                            options: [.mixWithOthers, .defaultToSpeaker])
                    try session.setActive(true)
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
