import AVFoundation
import Speech
import SwiftUI

/// Listens through the microphone (to the radio you wear) for someone saying "go",
/// and reports the instant the word began.
///
/// Speech recognition notices the word a moment after it is said; the loudness history
/// (see `OnsetFinder`) then pins down where it actually started, to the hundredth.
@MainActor
final class GoListener: ObservableObject {
    enum State: Equatable {
        case off, starting, listening, noPermission
        case failed(String)
    }

    @Published private(set) var state: State = .off
    /// Recent loudness, 0...1, for a level meter.
    @Published private(set) var level: Float = 0
    /// The last few words heard, so you can see it is working.
    @Published private(set) var heard = ""

    /// Called with the uptime the "go" began, and whether that is only an estimate (the word was
    /// recognised but its start couldn't be found in the sound). Can be called again within a couple
    /// of seconds with a better answer (for "go, go, go", once all three are recognised).
    var onGo: ((TimeInterval, Bool) -> Void)?

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var task: SFSpeechRecognitionTask?
    private var restart: Task<Void, Never>?
    private var goesInRequest = 0
    private var lastFired: Double = 0
    private let audio = AudioBox()

    /// Shared with the audio thread.
    private final class AudioBox: @unchecked Sendable {
        let lock = NSLock()
        var request: SFSpeechAudioBufferRecognitionRequest?
        var frames: [OnsetFinder.Sample] = []
        var ring: [Float] = []
        var ringStart = 0.0
        var rate = 48_000.0

        func add(_ buffer: AVAudioPCMBuffer, start: Double) {
            guard let data = buffer.floatChannelData?[0] else { return }
            let samples = UnsafeBufferPointer(start: data, count: Int(buffer.frameLength))
            let rate = buffer.format.sampleRate
            let newFrames = OnsetFinder.frames(samples, rate: rate, start: start)
            lock.lock()
            defer { lock.unlock() }
            request?.append(buffer)
            self.rate = rate
            // Keep about 6 seconds of sound and loudness.
            if ring.isEmpty || abs(ringStart + Double(ring.count) / rate - start) > 0.05 {
                ring = []
                ringStart = start
            }
            ring.append(contentsOf: samples)
            let excess = ring.count - Int(rate * 6)
            if excess > 0 {
                ring.removeFirst(excess)
                ringStart += Double(excess) / rate
            }
            frames.append(contentsOf: newFrames)
            if let first = frames.firstIndex(where: { $0.time > start - 6 }), first > 0 {
                frames.removeFirst(first)
            }
        }

        func snapshotFrames() -> [OnsetFinder.Sample] {
            lock.lock(); defer { lock.unlock() }
            return frames
        }

        func clip(from: Double, to: Double) -> (samples: [Float], rate: Double, start: Double)? {
            lock.lock(); defer { lock.unlock() }
            let a = max(0, Int((from - ringStart) * rate)), b = min(ring.count, Int((to - ringStart) * rate))
            guard b > a else { return nil }
            return (Array(ring[a..<b]), rate, ringStart + Double(a) / rate)
        }
    }

    var isListening: Bool { state == .listening }

    func start() {
        guard state == .off || state == .noPermission || {
            if case .failed = state { return true } else { return false }
        }() else { return }
        state = .starting
        SFSpeechRecognizer.requestAuthorization { speech in
            AVAudioSession.sharedInstance().requestRecordPermission { mic in
                Task { @MainActor in
                    guard speech == .authorized, mic else {
                        self.state = .noPermission
                        return
                    }
                    self.begin()
                }
            }
        }
    }

    func stop() {
        restart?.cancel()
        restart = nil
        task?.cancel()
        task = nil
        audio.lock.lock()
        audio.request?.endAudio()
        audio.request = nil
        audio.lock.unlock()
        if engine.isRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        state = .off
        level = 0
    }

    private func begin() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement,
                                    options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let inputLatency = session.inputLatency
            let box = audio
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in
                // When this buffer's first sample reached the microphone, on the touch clock.
                let start = when.isHostTimeValid
                    ? AVAudioTime.seconds(forHostTime: when.hostTime) - inputLatency
                    : Clock.uptime() - Double(buffer.frameLength) / buffer.format.sampleRate
                box.add(buffer, start: start)
                var peak: Float = 0
                if let data = buffer.floatChannelData?[0] {
                    for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[i])) }
                }
                Task { @MainActor in self?.level = min(1, peak * 2) }
            }
            engine.prepare()
            try engine.start()
            state = .listening
            startRecognition()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Recognition requests have a time limit, so a fresh one is started every 45 seconds.
    private func startRecognition() {
        task?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = ["go", "go go go"]
        request.taskHint = .confirmation
        if recognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        audio.lock.lock()
        audio.request?.endAudio()
        audio.request = request
        audio.lock.unlock()
        goesInRequest = 0
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in self?.recognized(text, finished: finished) }
        }
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled else { return }
            self?.startRecognition()
        }
    }

    private func recognized(_ text: String?, finished: Bool) {
        if let text {
            let words = text.lowercased().split { !$0.isLetter }.map(String.init)
            heard = words.suffix(4).joined(separator: " ")
            let goes = words.filter { $0 == "go" }.count
            if goes > goesInRequest {
                goesInRequest = goes
                fire(trailingGoes: Self.trailingGoes(words))
            }
        }
        if finished, state == .listening {
            startRecognition()
        }
    }

    private static func trailingGoes(_ words: [String]) -> Int {
        var count = 0
        for word in words.reversed() {
            if word == "go" { count += 1 } else { break }
        }
        return max(1, count)
    }

    private func fire(trailingGoes: Int) {
        let now = Clock.uptime()
        // A first "go", or a better fix for one heard in the last 2 seconds.
        let isCorrection = now - lastFired < 2
        guard isCorrection || now - lastFired > 4 else { return }
        let frames = audio.snapshotFrames()
        var estimated = false
        var onset = OnsetFinder.goOnset(in: frames, heardAt: now, trailingGoes: trailingGoes)
        if onset == nil {
            // Looser search: any sound that starts after a short pause.
            onset = OnsetFinder.onsets(in: frames, from: now - 2.5, to: now, quietGap: 0.05, requireVoiced: false).last
        }
        if onset == nil {
            // Never ignore a recognised "go": estimate (recognition is usually about half a second behind)
            // and say so, so it can be checked with Hear it.
            guard !isCorrection else { return }
            onset = now - 0.6
            estimated = true
        }
        if !isCorrection { lastFired = now }
        onGo?(onset!, estimated)
    }



    /// Saves the radio sound from 1.5 s before to 1.5 s after the "go" (waits for the "after" part).
    /// Returns the file and where in it the "go" starts.
    func saveSound(around onset: TimeInterval, to url: URL) async -> Double? {
        let wait = onset + 1.6 - Clock.uptime()
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        guard let clip = audio.clip(from: onset - 1.5, to: onset + 1.5),
              let format = AVAudioFormat(standardFormatWithSampleRate: clip.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.samples.count)) else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(clip.samples.count)
        clip.samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: clip.samples.count)
        }
        do {
            try? FileManager.default.removeItem(at: url)
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            return onset - clip.start
        } catch {
            return nil
        }
    }
}

/// The radio sound around the "go": a waveform with where the "go" began (pink) and where START was
/// tapped by hand (orange), with playback. For checking the start afterwards.
struct GoSoundView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var peaks: [Float] = []
    @State private var duration = 0.0
    @State private var player: AVAudioPlayer?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if let race = timer.race(id: raceID), let file = race.goSound, let onset = race.goSoundOffset {
                    Text(race.goCorrection.map { String(format: "The clock started where \"go\" began (pink). Your tap (orange) was %.2f s later.", $0) }
                         ?? "The clock started where \"go\" began (pink).")
                        .font(.callout)
                    TimelineView(.animation(paused: !(player?.isPlaying ?? false))) { _ in
                        waveform(onset: onset, tap: race.goCorrection.map { onset + $0 })
                    }
                    .frame(height: 140)
                    HStack {
                        Text("−1.5 s").font(.caption2).foregroundColor(.secondary)
                        Spacer()
                        Text("+1.5 s").font(.caption2).foregroundColor(.secondary)
                    }
                    Button {
                        play(file)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .onAppear { load(file) }
                } else {
                    Text("No radio sound was saved for this race.").foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("The Go")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .onDisappear { player?.stop() }
    }

    private func waveform(onset: Double, tap: Double?) -> some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let x: (Double) -> CGFloat = { duration > 0 ? CGFloat($0 / duration) * w : 0 }
            ZStack(alignment: .topLeading) {
                Path { path in
                    for (i, peak) in peaks.enumerated() {
                        let px = CGFloat(i) / CGFloat(max(peaks.count - 1, 1)) * w
                        let half = CGFloat(peak) * h / 2
                        path.move(to: CGPoint(x: px, y: h / 2 - half))
                        path.addLine(to: CGPoint(x: px, y: h / 2 + half))
                    }
                }
                .stroke(Color.primary.opacity(0.6), lineWidth: 1)
                marker(at: x(onset), height: h, color: Neon.line, label: "go")
                if let tap, tap <= duration {
                    marker(at: x(tap), height: h, color: .orange, label: "tap")
                }
                if let player, player.isPlaying {
                    Rectangle().fill(Color.blue).frame(width: 2, height: h).offset(x: x(player.currentTime))
                }
            }
        }
    }

    private func marker(at x: CGFloat, height: CGFloat, color: Color, label: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.caption2.weight(.bold)).foregroundColor(color)
            Rectangle().fill(color).frame(width: 2, height: height - 14)
        }
        .fixedSize()
        .offset(x: x - 1)
    }

    private func load(_ file: String) {
        guard let audio = try? AVAudioFile(forReading: Store.soundURL(file)),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)),
              (try? audio.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        duration = Double(count) / audio.processingFormat.sampleRate
        let bins = 240
        let per = max(1, count / bins)
        var result: [Float] = []
        var top: Float = 0.0001
        for b in 0..<bins {
            var peak: Float = 0
            for i in (b * per)..<min(count, (b + 1) * per) { peak = max(peak, abs(data[i])) }
            result.append(peak)
            top = max(top, peak)
        }
        peaks = result.map { $0 / top }
    }

    private func play(_ file: String) {
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(contentsOf: Store.soundURL(file))
        player?.play()
    }
}
