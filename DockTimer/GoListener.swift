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
    /// Labs voice notes: everything heard so far in the current stretch of listening, as lower-case
    /// words, with a number that changes each time a new stretch begins (the words start again then).
    var onWords: (([String], Int) -> Void)?
    /// Extra words to expect (roster names), used from the next stretch of listening on.
    var extraPhrases: [String] = []

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var task: SFSpeechRecognitionTask?
    private var restart: Task<Void, Never>?
    private var goesInRequest = 0
    private var requestNumber = 0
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
        CrashLog.note("listener stop")
        defer { CrashLog.note("listener stop done") }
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
        CrashLog.note("listener begin")
        defer { CrashLog.note("listener begin done") }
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
        request.contextualStrings = ["go", "go go go", "ready set go", "ready set up", "ready set start", "start"]
            + extraPhrases
        request.taskHint = .confirmation
        if recognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        audio.lock.lock()
        audio.request?.endAudio()
        audio.request = request
        audio.lock.unlock()
        goesInRequest = 0
        requestNumber += 1
        let number = requestNumber
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let finished = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in self?.recognized(text, finished: finished, request: number) }
        }
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled else { return }
            self?.startRecognition()
        }
    }

    private func recognized(_ text: String?, finished: Bool, request: Int) {
        // A late answer from a stretch that has already been replaced.
        guard request == requestNumber else { return }
        if let text {
            onWords?(VoiceNotes.words(text), request)
            let words = text.lowercased().split { !$0.isLetter }.map(String.init)
            heard = words.suffix(4).joined(separator: " ")
            let goes = Self.startWords(words)
            if goes > goesInRequest {
                goesInRequest = goes
                fire(trailingGoes: Self.trailingGoes(words))
            }
        }
        if finished, state == .listening {
            startRecognition()
        }
    }

    /// How many start commands are in what was heard: "go", "start", and "up" only straight after "set"
    /// ("ready, set, up"; sometimes heard as "setup"), because "up" alone turns up in ordinary talk.
    static func startWords(_ words: [String]) -> Int {
        words.indices.filter { i in
            switch words[i] {
            case "go", "start", "setup": return true
            case "up": return i > 0 && words[i - 1] == "set"
            default: return false
            }
        }.count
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

/// A short saved sound: its waveform, and playback.
@MainActor
final class SoundClip: ObservableObject {
    @Published private(set) var peaks: [Float] = []
    @Published private(set) var duration = 0.0
    @Published private(set) var isPlaying = false
    private var player: AVAudioPlayer?
    private var url: URL?

    var currentTime: Double { player?.currentTime ?? 0 }

    func load(_ url: URL) {
        guard self.url != url else { return }
        self.url = url
        guard let audio = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)),
              (try? audio.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        duration = Double(count) / audio.processingFormat.sampleRate
        let bins = 300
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

    func play(from time: Double) {
        guard let url else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if player == nil { player = try? AVAudioPlayer(contentsOf: url) }
        player?.currentTime = max(0, min(time, duration))
        player?.play()
        isPlaying = true
        let length = duration - time
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, length) * 1e9) + 100_000_000)
            if player?.isPlaying != true { isPlaying = false }
        }
    }

    func stop() {
        player?.stop()
        isPlaying = false
    }
}

/// A waveform with labelled marks; drag on it to pick a moment.
struct SoundWaveform: View {
    struct Mark {
        let time: Double
        let color: Color
        let label: String
    }

    let peaks: [Float]
    let duration: Double
    let marks: [Mark]
    var playhead: Double?
    var onPick: ((Double) -> Void)?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let x: (Double) -> CGFloat = { duration > 0 ? CGFloat($0 / duration) * w : 0 }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.1))
                Path { path in
                    for (i, peak) in peaks.enumerated() {
                        let px = CGFloat(i) / CGFloat(max(peaks.count - 1, 1)) * w
                        let half = max(0.5, CGFloat(peak) * (h - 18) / 2)
                        path.move(to: CGPoint(x: px, y: 9 + (h - 18) / 2 - half))
                        path.addLine(to: CGPoint(x: px, y: 9 + (h - 18) / 2 + half))
                    }
                }
                .stroke(Color.primary.opacity(0.55), lineWidth: 1)
                ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                    if mark.time >= 0, mark.time <= duration {
                        VStack(spacing: 1) {
                            Text(mark.label).font(.caption2.weight(.bold)).foregroundColor(mark.color)
                            Rectangle().fill(mark.color).frame(width: 2, height: h - 14)
                        }
                        .fixedSize()
                        .offset(x: x(mark.time) - 1)
                    }
                }
                if let playhead {
                    Rectangle().fill(Color.blue).frame(width: 2, height: h).offset(x: x(playhead))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    guard duration > 0 else { return }
                    onPick?(min(max(0, Double(drag.location.x / w) * duration), duration))
                }
            )
        }
        .overlay(alignment: .bottom) {
            HStack {
                Text("−1.5 s").font(.caption2).foregroundColor(.secondary)
                Spacer()
                Text("+1.5 s").font(.caption2).foregroundColor(.secondary)
            }
            .offset(y: 16)
        }
    }
}
