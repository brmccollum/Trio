import AVFoundation
import SwiftUI

/// "Ready… Set… GO": the phone gives the start command itself and sounds a horn for the Go.
///
/// The horn is scheduled to play at an exact moment, so the race clock can start at the instant
/// the sound leaves the speaker. There is no human reaction time in it at all.
@MainActor
final class StartSignal: ObservableObject {
    enum Stage: Equatable {
        case idle, ready, set, go
    }

    @Published private(set) var stage: Stage = .idle

    private let speech = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var horn: AVAudioPCMBuffer?
    private var task: Task<Void, Never>?

    var isRunning: Bool { stage != .idle }

    /// Runs the sequence. `onGo` gets the horn's start time on the touch clock (uptime seconds).
    func run(onGo: @escaping (TimeInterval) -> Void) {
        cancel()
        task = Task {
            do {
                try prepareAudio()
                stage = .ready
                say("Ready")
                try await Task.sleep(nanoseconds: 2_200_000_000)
                stage = .set
                say("Set")
                // A random hold, like a real starter, so no one can anticipate the Go.
                let hold = Double.random(in: 1.5...3.0)
                try await Task.sleep(nanoseconds: UInt64((hold - 0.25) * 1e9))
                let goUptime = scheduleHorn(after: 0.25)
                try await Task.sleep(nanoseconds: 250_000_000)
                stage = .go
                onGo(goUptime)
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                player.stop()
            }
            stage = .idle
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        speech.stopSpeaking(at: .immediate)
        player.stop()
        stage = .idle
    }

    private func say(_ word: String) {
        let utterance = AVSpeechUtterance(string: word)
        utterance.rate = 0.42
        utterance.volume = 1
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        speech.speak(utterance)
    }

    private func prepareAudio() throws {
        let session = AVAudioSession.sharedInstance()
        // Plays even with the silent switch on.
        try session.setCategory(.playback, mode: .default, options: [.duckOthers])
        try session.setActive(true)
        if horn == nil {
            let format = AVAudioFormat(standardFormatWithSampleRate: engine.outputNode.outputFormat(forBus: 0).sampleRate,
                                       channels: 1)!
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            horn = Self.makeHorn(format: format)
        }
        if !engine.isRunning { try engine.start() }
    }

    /// Schedules the horn a moment ahead at an exact host time, and returns when it will be heard,
    /// on the same clock as touch timestamps.
    private func scheduleHorn(after delay: TimeInterval) -> TimeInterval {
        guard let horn else { return Clock.uptime() }
        let playAt = AVAudioTime.hostTime(forSeconds: AVAudioTime.seconds(forHostTime: mach_absolute_time()) + delay)
        player.stop()
        player.scheduleBuffer(horn, at: nil)
        player.play(at: AVAudioTime(hostTime: playAt))
        // The speaker lags the scheduled time by the output latency.
        return AVAudioTime.seconds(forHostTime: playAt) + AVAudioSession.sharedInstance().outputLatency
    }

    /// A loud, rough start horn: 0.8 s of a clipped two-tone, with a sharp attack so the start is clear.
    private static func makeHorn(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let count = AVAudioFrameCount(rate * 0.8)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = count
        for i in 0..<Int(count) {
            let t = Double(i) / rate
            let tone = sin(2 * .pi * 440 * t) + 0.6 * sin(2 * .pi * 660 * t) + 0.4 * sin(2 * .pi * 880 * t)
            let clipped = max(-0.9, min(0.9, tone * 1.6))
            let fade = min(1, t / 0.003) * min(1, (0.8 - t) / 0.05)
            samples[i] = Float(clipped * fade)
        }
        return buffer
    }
}

/// The Ready · Set · Go button: shows the stage while running, and cancels if tapped again.
struct StartSignalButton: View {
    @ObservedObject var signal: StartSignal
    var height: CGFloat = 56
    let onGo: (TimeInterval) -> Void

    var body: some View {
        Button {
            if signal.isRunning { signal.cancel() } else { signal.run(onGo: onGo) }
        } label: {
            Text(label)
                .font(.title3.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(color)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private var label: String {
        switch signal.stage {
        case .idle: return "Ready · Set · Go"
        case .ready: return "Ready…  (tap to stop)"
        case .set: return "Set…  (tap to stop)"
        case .go: return "GO!"
        }
    }

    private var color: Color {
        switch signal.stage {
        case .idle: return .purple
        case .ready, .set: return .orange
        case .go: return .green
        }
    }
}
