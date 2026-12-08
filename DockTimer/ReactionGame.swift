import AVFoundation
import Charts
import SwiftUI

/// Labs: a reaction game. The phone calls a start out loud ("ready... set... go") with uneven pauses and
/// tricks, and times how long the player takes to tap after the start word began.

// MARK: - Results kept on the phone

struct ReactionAttempt: Codable, Identifiable {
    enum Outcome: String, Codable {
        /// Tapped after the start word.
        case hit
        /// Tapped before any start word, or when none was called.
        case falseStart
        /// A start was called and nobody tapped.
        case miss
        /// No start was called and the player rightly stayed still.
        case held
    }

    var id = UUID()
    var player: String
    var date: Date
    /// Reaction in milliseconds, for a hit.
    var ms: Double?
    var outcome: Outcome
    /// What was called, e.g. "ready set go".
    var call: String
    var hard: Bool?
}

enum ReactionLog {
    private static var file: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("reaction.json")
    }

    static func load() -> [ReactionAttempt] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([ReactionAttempt].self, from: data)) ?? []
    }

    static func save(_ all: [ReactionAttempt]) {
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: file, options: .atomic) }
    }

    /// Clean reaction times for one player, oldest first.
    static func times(_ all: [ReactionAttempt], player: String) -> [Double] {
        all.filter { $0.player == player && $0.outcome == .hit }.compactMap(\.ms)
    }

    static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

/// True while the game is calling starts out loud, so the timer's "Listen for Go" does not start a race
/// on the game's own voice.
enum ReactionGameState {
    static var playing = false
}

// MARK: - The voice

/// Speaks the calls. Each word is made into sound ahead of time and played at an exact moment, so the
/// instant the start word begins is known to a few thousandths of a second.
@MainActor
final class ReactionVoice: ObservableObject {
    @Published private(set) var ready = false
    /// The words could not be prepared, so the phone's ordinary speech is used and times are rougher.
    @Published private(set) var approximate = false

    static let words = ["ready", "set", "go", "up", "steady", "hold", "stop", "no", "relax"]

    private let synth = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var sounds: [String: AVAudioPCMBuffer] = [:]
    private var wired = false
    private var spoken: [Task<Void, Never>] = []

    func prepare() async {
        guard !ready else { return }
        let session = AVAudioSession.sharedInstance()
        // Plays even with the ring switch on silent. If the timer is listening, leave its set-up alone.
        if session.category != .playAndRecord { try? session.setCategory(.playback, mode: .default) }
        try? session.setActive(true)

        var format: AVAudioFormat?
        for word in Self.words {
            guard let samples = await render(word), !samples.values.isEmpty else { continue }
            let wordFormat = format ?? AVAudioFormat(standardFormatWithSampleRate: samples.rate, channels: 1)
            guard let wordFormat, wordFormat.sampleRate == samples.rate,
                  let buffer = AVAudioPCMBuffer(pcmFormat: wordFormat, frameCapacity: AVAudioFrameCount(samples.values.count)),
                  let channel = buffer.floatChannelData?[0] else { continue }
            format = wordFormat
            for (index, value) in samples.values.enumerated() { channel[index] = value }
            buffer.frameLength = AVAudioFrameCount(samples.values.count)
            sounds[word] = buffer
        }
        if let format, sounds["go"] != nil, sounds["ready"] != nil, sounds["set"] != nil {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            do {
                try engine.start()
                player.play()
                wired = true
            } catch {
                wired = false
            }
        }
        approximate = !wired
        ready = true
    }

    func shutDown() {
        silence()
        if wired {
            player.stop()
            engine.stop()
        }
    }

    /// How long a word takes to say.
    func length(of word: String) -> Double {
        guard wired, let buffer = sounds[word] else { return 0.45 }
        return Double(buffer.frameLength) / buffer.format.sampleRate
    }

    /// Says `word` starting at `time` (the touch clock, seconds). Returns the moment the sound really
    /// begins at the speaker.
    @discardableResult
    func say(_ word: String, at time: Double) -> Double {
        if wired, let buffer = sounds[word] {
            let delay = max(AVAudioSession.sharedInstance().outputLatency, engine.outputNode.presentationLatency)
            if !engine.isRunning {
                try? engine.start()
                player.play()
            }
            player.scheduleBuffer(buffer, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: time)))
            return time + delay
        }
        // Rougher: ordinary speech, started as near the moment as the phone manages.
        let task = Task { @MainActor [synth] in
            let wait = time - Clock.uptime()
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            guard !Task.isCancelled else { return }
            let utterance = AVSpeechUtterance(string: word)
            utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            synth.speak(utterance)
        }
        spoken.append(task)
        return time + 0.12
    }

    /// Stops anything still to be said.
    func silence() {
        spoken.forEach { $0.cancel() }
        spoken = []
        synth.stopSpeaking(at: .immediate)
        if wired {
            player.stop()
            player.play()
        }
    }

    private final class Gather: @unchecked Sendable {
        let lock = NSLock()
        var values: [Float] = []
        var rate = 0.0
        var finished = false
    }

    /// One word as plain samples, with the silence before and after it cut off.
    private func render(_ word: String) async -> (values: [Float], rate: Double)? {
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        let gather = Gather()
        let result: (values: [Float], rate: Double)? = await withCheckedContinuation { continuation in
            func finish() {
                gather.lock.lock()
                let first = !gather.finished
                gather.finished = true
                let values = gather.values, rate = gather.rate
                gather.lock.unlock()
                if first { continuation.resume(returning: rate > 0 ? (values, rate) : nil) }
            }
            synth.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    finish()
                    return
                }
                let count = Int(pcm.frameLength)
                var piece = [Float](repeating: 0, count: count)
                if let data = pcm.floatChannelData?[0] {
                    for index in 0..<count { piece[index] = data[index] }
                } else if let data = pcm.int16ChannelData?[0] {
                    for index in 0..<count { piece[index] = Float(data[index]) / 32768 }
                } else if let data = pcm.int32ChannelData?[0] {
                    for index in 0..<count { piece[index] = Float(data[index]) / 2_147_483_648 }
                } else {
                    return
                }
                gather.lock.lock()
                gather.values.append(contentsOf: piece)
                gather.rate = pcm.format.sampleRate
                gather.lock.unlock()
            }
            // Some voices never send the empty buffer that marks the end.
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) { finish() }
        }
        guard let result, !result.values.isEmpty else { return nil }
        let peak = result.values.map { abs($0) }.max() ?? 0
        guard peak > 0.001 else { return nil }
        let floor = max(0.02, peak * 0.08)
        guard let first = result.values.firstIndex(where: { abs($0) > floor }),
              let last = result.values.lastIndex(where: { abs($0) > floor }) else { return nil }
        let lead = Int(result.rate * 0.003), tail = Int(result.rate * 0.04)
        let from = max(0, first - lead), to = min(result.values.count - 1, last + tail)
        return (Array(result.values[from...to]), result.rate)
    }
}

// MARK: - The game

@MainActor
final class ReactionGame: ObservableObject {
    enum Stage: Equatable {
        case waiting
        case calling
        case result(title: String, detail: String, good: Bool)
        case finished
    }

    static let rounds = 10
    static let starts: Set<String> = ["go", "up"]

    @Published private(set) var stage: Stage = .waiting
    @Published private(set) var round = 0
    @Published private(set) var session: [ReactionAttempt] = []
    @Published private(set) var all: [ReactionAttempt] = ReactionLog.load()

    let player: String
    let voice: ReactionVoice
    var hard = true

    private var goTime: Double?
    private var call: [String] = []
    private var token = 0

    init(player: String, voice: ReactionVoice) {
        self.player = player
        self.voice = voice
    }

    func begin() {
        session = []
        round = 0
        nextRound()
    }

    func quit() {
        token += 1
        voice.silence()
        stage = .waiting
    }

    /// The pad was touched at `time` (touch clock).
    func tap(at time: Double) {
        switch stage {
        case .waiting, .finished:
            begin()
        case .result:
            break
        case .calling:
            if let go = goTime, time >= go + 0.1 {
                let ms = (time - go) * 1000
                finishRound(.hit, ms: ms, title: String(format: "%.0f ms", ms), detail: praise(ms), good: true)
            } else if let go = goTime, time >= go {
                finishRound(.falseStart, ms: nil, title: "Jumped it",
                            detail: "Under a tenth of a second is a guess, not a reaction.", good: false)
            } else {
                voice.silence()
                finishRound(.falseStart, ms: nil, title: "False start",
                            detail: goTime == nil ? "No start was called that time." : "The start had not been called yet.",
                            good: false)
            }
        }
    }

    private func praise(_ ms: Double) -> String {
        let past = ReactionLog.times(all, player: player)
        if let best = past.min(), ms < best { return "Your fastest ever." }
        if let usual = ReactionLog.average(Array(past.suffix(20))) {
            let gap = ms - usual
            return gap < 0 ? String(format: "%.0f ms quicker than your usual.", -gap)
                           : String(format: "%.0f ms slower than your usual.", gap)
        }
        return "First ones on the board."
    }

    private func nextRound() {
        guard round < Self.rounds else {
            stage = .finished
            return
        }
        round += 1
        token += 1
        let mine = token
        call = pattern()
        stage = .calling

        // An uneven wait before the first word, then uneven gaps between words.
        var time = Clock.uptime() + Double.random(in: 1.0...2.8)
        goTime = nil
        for word in call {
            let onset = voice.say(word, at: time)
            if goTime == nil, Self.starts.contains(word) { goTime = onset }
            time += voice.length(of: word) + gap()
        }
        let lastWordEnd = time
        let limit = goTime.map { $0 + 1.5 } ?? lastWordEnd + 1.2
        Task { @MainActor in
            let wait = limit - Clock.uptime()
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
            guard mine == token, stage == .calling else { return }
            if goTime == nil {
                voice.say("relax", at: Clock.uptime() + 0.05)
                finishRound(.held, ms: nil, title: "Good hold", detail: "No start was called. You did not bite.", good: true)
            } else {
                finishRound(.miss, ms: nil, title: "Missed it", detail: "The start was called and no tap came.", good: false)
            }
        }
    }

    private func finishRound(_ outcome: ReactionAttempt.Outcome, ms: Double?, title: String, detail: String, good: Bool) {
        token += 1
        let mine = token
        let attempt = ReactionAttempt(player: player, date: Date(), ms: ms, outcome: outcome,
                                      call: call.joined(separator: " "), hard: hard)
        session.append(attempt)
        all.append(attempt)
        ReactionLog.save(all)
        stage = .result(title: title, detail: detail, good: good)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard mine == token else { return }
            nextRound()
        }
    }

    /// What to call this round. Plain starts most of the time; in hard mode, tricks as well.
    private func pattern() -> [String] {
        var choices: [[String]] = [
            ["ready", "set", "go"], ["ready", "set", "go"], ["ready", "set", "go"],
            ["ready", "set", "up"], ["ready", "set", "up"],
            ["ready", "go"], ["ready", "up"], ["set", "go"], ["go"], ["up"],
        ]
        if hard {
            choices += [
                ["ready", "set", "set", "go"], ["ready", "ready", "set", "go"], ["ready", "steady", "go"],
                ["ready", "set", "hold", "go"], ["ready", "set", "no", "up"], ["ready", "set", "hold", "up"],
                // No start at all: the right answer is to stay still.
                ["ready", "set"], ["ready", "set", "stop"], ["ready", "set", "hold"], ["ready", "steady", "no"],
            ]
        }
        // Never the same call twice running.
        let last = session.last?.call
        return choices.filter { $0.joined(separator: " ") != last }.randomElement() ?? ["ready", "set", "go"]
    }

    /// The pause between two words: sometimes snappy, sometimes drawn out.
    private func gap() -> Double {
        guard hard else { return Double.random(in: 0.8...3.0) }
        switch Int.random(in: 0..<100) {
        case 0..<25: return Double.random(in: 0.3...0.7)
        case 25..<70: return Double.random(in: 0.9...2.0)
        default: return Double.random(in: 2.5...4.5)
        }
    }
}

// MARK: - Screens

/// Labs > Reaction game: pick who is playing.
struct ReactionHome: View {
    @AppStorage("reactionPlayers") private var playersStored = "Bryan\nDeclyn\nLochlyn\nKannon\nWhitney"
    @AppStorage("reactionHard") private var hard = true
    @State private var all: [ReactionAttempt] = []
    @State private var newName = ""

    private var players: [String] {
        playersStored.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        List {
            Section {
                ForEach(players, id: \.self) { name in
                    NavigationLink {
                        ReactionPlay(player: name, hard: hard)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name).font(.title3.weight(.semibold))
                            Text(summary(name)).font(.footnote).foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .onDelete { offsets in
                    var names = players
                    names.remove(atOffsets: offsets)
                    playersStored = names.joined(separator: "\n")
                }
                HStack {
                    TextField("Add a player", text: $newName).onSubmit(add)
                    Button("Add", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Who is playing?")
            } footer: {
                Text("Swipe a name to take it off the list. Their past times are kept.")
            }
            Section {
                Toggle("Hard: tricks and uneven timing", isOn: $hard)
            } footer: {
                Text("The phone calls a start out loud and you tap the moment you hear GO or UP. Hard adds very short and very long pauses, repeated words, and calls with no start at all, where the right answer is not to move. Ten calls a game. Turn the volume up.")
            }
            let ranked = players.compactMap { name -> (String, Double)? in
                ReactionLog.average(Array(ReactionLog.times(all, player: name).suffix(20))).map { (name, $0) }
            }.sorted { $0.1 < $1.1 }
            if ranked.count > 1 {
                Section("Quickest lately (average of the last 20)") {
                    ForEach(Array(ranked.enumerated()), id: \.offset) { place, entry in
                        HStack {
                            Text("\(place + 1). \(entry.0)")
                            Spacer()
                            Text(String(format: "%.0f ms", entry.1)).font(.headline.monospacedDigit())
                        }
                    }
                }
            }
        }
        .navigationTitle("Reaction game")
        .onAppear { all = ReactionLog.load() }
    }

    private func summary(_ name: String) -> String {
        let times = ReactionLog.times(all, player: name)
        guard let best = times.min(), let recent = ReactionLog.average(Array(times.suffix(20))) else {
            return "No times yet"
        }
        return String(format: "Lately %.0f ms · best %.0f ms · %d starts", recent, best, times.count)
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if !players.contains(name) { playersStored = (players + [name]).joined(separator: "\n") }
        newName = ""
    }
}

/// One player's game: a big pad to hit, and the result of each call.
struct ReactionPlay: View {
    let player: String
    let hard: Bool
    @StateObject private var voice = ReactionVoice()
    @StateObject private var holder = Holder()

    /// Makes the game once the voice exists.
    @MainActor
    final class Holder: ObservableObject {
        @Published var game: ReactionGame?
    }

    var body: some View {
        VStack(spacing: 0) {
            if let game = holder.game {
                ReactionBoard(game: game, voice: voice)
            } else {
                Spacer()
                ProgressView("Getting the voice ready…")
                Spacer()
            }
        }
        .navigationTitle(player)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink("Progress") { ReactionProgress(player: player) }
            }
        }
        .task {
            await voice.prepare()
            if holder.game == nil {
                let game = ReactionGame(player: player, voice: voice)
                game.hard = hard
                holder.game = game
            }
        }
        .onAppear { ReactionGameState.playing = true }
        .onDisappear {
            ReactionGameState.playing = false
            holder.game?.quit()
        }
    }
}

private struct ReactionBoard: View {
    @ObservedObject var game: ReactionGame
    @ObservedObject var voice: ReactionVoice

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(game.round == 0 ? "Ten calls" : "Call \(min(game.round, ReactionGame.rounds)) of \(ReactionGame.rounds)")
                    .font(.headline)
                Spacer()
                if let average = ReactionLog.average(game.session.compactMap(\.ms)) {
                    Text(String(format: "This game %.0f ms", average)).font(.headline.monospacedDigit())
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            Text("Tap only when you hear GO or UP.")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
            if voice.approximate {
                Text("This phone could not prepare the voice ahead of time, so times here are rougher than usual.")
                    .font(.footnote).foregroundColor(.orange).padding(.horizontal)
            }
            TapPad(color: padColor, acceptsKeyboard: false) { time in
                game.tap(at: time)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay { padWords.allowsHitTesting(false) }
            .padding(12)
            if game.stage == .calling || game.round > 0, game.stage != .finished {
                Button("Stop this game", role: .destructive) { game.quit() }
                    .padding(.bottom, 10)
            }
        }
    }

    private var padColor: UIColor {
        switch game.stage {
        case .waiting, .finished: return .systemGreen
        case .calling: return .darkGray
        case .result(_, _, let good): return good ? .systemBlue : .systemRed
        }
    }

    @ViewBuilder
    private var padWords: some View {
        switch game.stage {
        case .waiting:
            VStack(spacing: 8) {
                Text("TAP TO BEGIN").font(.system(size: 40, weight: .black))
                Text("Then listen. Eyes off the screen if you like.").font(.headline)
            }
            .foregroundColor(.black.opacity(0.75))
        case .calling:
            Text("Listen…").font(.system(size: 44, weight: .heavy)).foregroundColor(.white.opacity(0.85))
        case .result(let title, let detail, _):
            VStack(spacing: 10) {
                Text(title).font(.system(size: 64, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
                Text(detail).font(.headline).multilineTextAlignment(.center)
            }
            .foregroundColor(.white)
            .padding()
        case .finished:
            VStack(spacing: 8) {
                let times = game.session.compactMap(\.ms)
                let falseStarts = game.session.filter { $0.outcome == .falseStart }.count
                let misses = game.session.filter { $0.outcome == .miss }.count
                Text("Game over").font(.title.weight(.black))
                if let average = ReactionLog.average(times), let best = times.min() {
                    Text(String(format: "Average %.0f ms", average)).font(.system(size: 40, weight: .black, design: .rounded))
                    Text(String(format: "Best %.0f ms", best)).font(.title3.weight(.semibold))
                } else {
                    Text("No clean starts").font(.title2.weight(.bold))
                }
                Text("\(falseStarts) false start\(falseStarts == 1 ? "" : "s") · \(misses) missed")
                    .font(.headline)
                Text("TAP TO PLAY AGAIN").font(.title3.weight(.black)).padding(.top, 10)
            }
            .foregroundColor(.black.opacity(0.8))
            .padding()
        }
    }
}

/// How one player's reaction has changed over time.
struct ReactionProgress: View {
    let player: String
    @State private var mine: [ReactionAttempt] = []

    private struct Day: Identifiable {
        let id: Date
        let average: Double
        let best: Double
        let starts: Int
        let falseStarts: Int
    }

    private var days: [Day] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: mine) { calendar.startOfDay(for: $0.date) }
        return grouped.compactMap { day, attempts -> Day? in
            let times = attempts.filter { $0.outcome == .hit }.compactMap(\.ms)
            guard let average = ReactionLog.average(times), let best = times.min() else { return nil }
            return Day(id: day, average: average, best: best, starts: times.count,
                       falseStarts: attempts.filter { $0.outcome == .falseStart }.count)
        }.sorted { $0.id < $1.id }
    }

    var body: some View {
        let times = mine.filter { $0.outcome == .hit }.compactMap(\.ms)
        List {
            if times.isEmpty {
                Text("No times yet. Play a game first.").foregroundColor(.secondary)
            } else {
                Section("Each start, oldest to newest") {
                    Chart {
                        ForEach(Array(times.enumerated()), id: \.offset) { index, ms in
                            PointMark(x: .value("Start", index + 1), y: .value("ms", ms))
                                .foregroundStyle(.blue.opacity(0.5))
                                .symbolSize(24)
                        }
                        ForEach(Array(rolling(times).enumerated()), id: \.offset) { index, ms in
                            LineMark(x: .value("Start", index + 1), y: .value("ms", ms))
                                .foregroundStyle(.orange)
                                .lineStyle(StrokeStyle(lineWidth: 3))
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 220)
                    Text("Dots are single starts. The orange line is the average of the last ten, so a line going down means you are getting quicker.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                Section("Numbers") {
                    row("Fastest ever", times.min())
                    row("Average, last 20", ReactionLog.average(Array(times.suffix(20))))
                    row("Average, first 20", ReactionLog.average(Array(times.prefix(20))))
                    if times.count >= 40, let early = ReactionLog.average(Array(times.prefix(20))),
                       let late = ReactionLog.average(Array(times.suffix(20))) {
                        HStack {
                            Text("Change since you began")
                            Spacer()
                            Text(String(format: "%+.0f ms", late - early))
                                .font(.headline.monospacedDigit())
                                .foregroundColor(late <= early ? .green : .red)
                        }
                    }
                    let tries = mine.count
                    let falseStarts = mine.filter { $0.outcome == .falseStart }.count
                    HStack {
                        Text("False starts")
                        Spacer()
                        Text("\(falseStarts) of \(tries) calls").font(.headline.monospacedDigit())
                    }
                }
                Section("By day") {
                    ForEach(days.reversed()) { day in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(day.id.formatted(date: .abbreviated, time: .omitted))
                                Text("\(day.starts) starts · \(day.falseStarts) false")
                                    .font(.footnote).foregroundColor(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(String(format: "%.0f ms", day.average)).font(.headline.monospacedDigit())
                                Text(String(format: "best %.0f", day.best)).font(.footnote.monospacedDigit()).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("\(player): progress")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { mine = ReactionLog.load().filter { $0.player == player } }
    }

    private func rolling(_ times: [Double]) -> [Double] {
        times.indices.map { index in
            let window = times[max(0, index - 9)...index]
            return window.reduce(0, +) / Double(window.count)
        }
    }

    private func row(_ title: String, _ value: Double?) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value.map { String(format: "%.0f ms", $0) } ?? "—").font(.headline.monospacedDigit())
        }
    }
}
