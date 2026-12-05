import AVFoundation
import SwiftUI

/// Labs "Multi-race link": several races on the water at once, each with its own clock and tap pad.
/// Finished races go into History like any other race.
@MainActor
final class HeatBoard: ObservableObject {
    struct Heat: Identifiable, Codable {
        var race: Race
        let number: Int
        /// Start on the continuous clock.
        var start: Double
        var id: UUID { race.id }
    }

    static let maxHeats = 4
    @Published private(set) var heats: [Heat] = [] {
        didSet { persist() }
    }
    /// True when the races on the board were picked up after the app closed or crashed.
    @Published private(set) var recovered = false
    private var nextNumber = 1
    private let timer: RaceTimer

    private struct Live: Codable {
        var heats: [Heat]
        var stamp = LiveStamp()
    }
    private static let liveKey = "liveHeats"

    /// Each finish as it is tapped (for the live feed to the starter).
    var onFinish: ((Heat, Int, Double) -> Void)?
    /// A race finished (STOP held), with its finishes.
    var onDone: ((Heat) -> Void)?

    init(timer: RaceTimer) {
        self.timer = timer
        // Races that were on the water when the app last closed carry on from their real starts.
        guard let data = UserDefaults.standard.data(forKey: Self.liveKey),
              let live = try? JSONDecoder().decode(Live.self, from: data) else { return }
        let defaults = UserDefaults.standard
        let boardOn = defaults.bool(forKey: "labsOn") && defaults.bool(forKey: "labsMultiRace")
        var restored: [Heat] = []
        for var heat in live.heats {
            if boardOn, let start = live.stamp.restore(heat.start) {
                heat.start = start
                restored.append(heat)
            } else if heat.race.isWorthKeeping, timer.race(id: heat.id) == nil {
                // Too old, or the board is switched off: keep what was timed.
                timer.archive(heat.race)
            }
        }
        nextNumber = (restored.map(\.number).max() ?? 0) + 1
        recovered = !restored.isEmpty
        heats = restored
        persist()
    }

    private func persist() {
        if heats.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.liveKey)
        } else if let data = try? JSONEncoder().encode(Live(heats: heats)) {
            UserDefaults.standard.set(data, forKey: Self.liveKey)
        }
    }

    /// Starts a race at `start` (continuous clock). `number` comes from the starter phone.
    @discardableResult
    func start(at start: Double, number: Int?, fromStarter: Bool) -> Heat? {
        if let number, heats.contains(where: { $0.number == number }) { return nil }
        guard heats.count < Self.maxHeats else { return nil }
        let n = number ?? nextNumber
        nextNumber = max(nextNumber, n + 1)
        let race = Race(startedAt: Date().addingTimeInterval(start - Clock.continuous()), splits: [],
                        linkedStart: fromStarter ? true : nil)
        let heat = Heat(race: race, number: n, start: start)
        if heats.isEmpty { recovered = false }
        heats.append(heat)
        return heat
    }

    func tap(_ heatID: UUID, uptime: TimeInterval) {
        guard let i = heats.firstIndex(where: { $0.id == heatID }) else { return }
        let split = Clock.continuousTime(forEventUptime: uptime) - heats[i].start
        guard split >= RaceTimer.startGuard else { return }
        heats[i].race.splits.append(split)
        heats[i].race.splits.sort()
        let place = (heats[i].race.splits.firstIndex(of: split) ?? 0) + 1
        onFinish?(heats[i], place, split)
    }

    func deleteLastFinish(_ heatID: UUID) {
        guard let i = heats.firstIndex(where: { $0.id == heatID }), !heats[i].race.splits.isEmpty else { return }
        heats[i].race.splits.removeLast()
    }

    /// Ends a race and files it in History. Returns it (for attaching video later).
    @discardableResult
    func stop(_ heatID: UUID, keepEvenIfEmpty: Bool) -> Heat? {
        guard let i = heats.firstIndex(where: { $0.id == heatID }) else { return nil }
        var heat = heats.remove(at: i)
        heat.race.tappedSplits = heat.race.splits
        let names = heat.race.ledgerNames
        if names.contains(where: { !$0.isEmpty }) { heat.race.names = names }
        if keepEvenIfEmpty || heat.race.isWorthKeeping { timer.archive(heat.race) }
        onDone?(heat)
        return heat
    }

    /// A false start from the starter: drop that race if nobody has finished.
    func cancel(number: Int?) {
        let target = number == nil ? heats.last : heats.first { $0.number == number }
        guard let target, target.race.splits.isEmpty else { return }
        heats.removeAll { $0.id == target.id }
    }

    func elapsed(_ heat: Heat) -> Double { Clock.continuous() - heat.start }

    /// Labs voice notes for a race still on the water.
    func setVoiceNotes(_ heatID: UUID, title: String?, racers: [String], heard: String) {
        guard let i = heats.firstIndex(where: { $0.id == heatID }) else { return }
        heats[i].race.title = title
        heats[i].race.racers = racers.isEmpty ? nil : racers
        heats[i].race.heardNotes = heard.isEmpty ? nil : heard
    }
}

/// The finish phone's screen in multi-race mode: one pad per race in a grid, with the camera behind
/// in Video mode.
struct MultiRaceBoard: View {
    @ObservedObject var board: HeatBoard
    @ObservedObject var timer: RaceTimer
    @ObservedObject var camera: VideoRecorder
    @ObservedObject var link: StartLink
    @ObservedObject var listener: GoListener
    /// Labs voice notes are on: what is said goes to the newest race.
    let voiceNotes: Bool
    @Binding var mode: TimerMode
    @Binding var finishLine: FinishLine
    @Binding var showHistory: Bool
    @Binding var showLink: Bool
    /// Races being filmed in the current recording, with their starts.
    @State private var filming: [(id: UUID, start: Double)] = []
    @AppStorage("trimVideo") private var trimVideo = true
    @AppStorage("labsMultiRace") private var labsMultiRace = true
    @State private var showNotesHelp = false

    private static let tints: [Color] = [.orange, .cyan, .purple, .green]

    var body: some View {
        VStack(spacing: 6) {
            header
            ZStack {
                if mode == .video {
                    Color.black
                    if camera.status == .ready { CameraPreview(session: camera.session) }
                }
                grid
                if mode == .video {
                    FinishLineOverlay(line: $finishLine, videoSize: camera.videoSize,
                                      editable: board.heats.isEmpty && camera.status == .ready)
                }
            }
        }
        .onChange(of: board.heats.map(\.id)) { _ in updateFilming() }
        .onChange(of: camera.status) { _ in updateFilming() }
    }

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Picker("Mode", selection: $mode) {
                    ForEach(TimerMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!board.heats.isEmpty)
                Button { showLink = true } label: {
                    Image(systemName: link.role == .finish ? "link.circle.fill" : "link")
                        .font(.title3)
                        .foregroundColor(link.role == .finish ? (link.peerLinked ? .green : .orange) : .accentColor)
                }
                // One tap back to the single-race screen.
                Button {
                    labsMultiRace = false
                } label: {
                    Image(systemName: "square.grid.2x2.fill").font(.title3).foregroundColor(.purple)
                }
                .disabled(!board.heats.isEmpty)
                .accessibilityLabel("Switch back to one race")
                Button("History") { showHistory = true }
                    .disabled(!board.heats.isEmpty)
            }
            HStack {
                Label("Multi-race (Labs)", systemImage: "square.grid.2x2")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.purple)
                Spacer()
                if link.role == .finish { LinkStatus(link: link) }
            }
            if camera.isRecording {
                Text("● filming all races").font(.caption.weight(.bold)).foregroundColor(.red)
            }
            if board.recovered, !board.heats.isEmpty {
                Label("Picked up where it left off. Clocks run from the real starts.", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if voiceNotes {
                Label(notesStatus, systemImage: "mic.fill")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { showNotesHelp = true }
                    .sheet(isPresented: $showNotesHelp) {
                        NavigationStack { VoiceNotesHelp(heard: board.heats.last?.race.heardNotes ?? "") }
                    }
            }
            let count = board.heats.count
            if !link.peerLinked, (1..<HeatBoard.maxHeats).contains(count) {
                TapPad(color: .systemGreen, acceptsKeyboard: false) { timestamp in
                    guard board.heats.count == count else { return }
                    startByHand(at: timestamp)
                }
                .frame(height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    Label("Start another race", systemImage: "plus")
                        .font(.headline)
                        .foregroundColor(.black)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .accessibilityLabel("Start another race")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    startByHand(at: ProcessInfo.processInfo.systemUptime)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var notesStatus: String {
        switch listener.state {
        case .noPermission: return "Voice notes: allow Microphone and Speech in Settings"
        case .failed(let why): return "Voice notes: \(why)"
        case .listening where !board.heats.isEmpty:
            return listener.heard.isEmpty ? "Listening: say names for the newest race" : "heard: \(listener.heard)"
        default: return "Voice notes on: listens while races are running"
        }
    }

    @ViewBuilder
    private var grid: some View {
        let heats = board.heats
        GeometryReader { geo in
            let spacing: CGFloat = 8
            if heats.isEmpty {
                waitingPad.padding(spacing)
            } else if heats.count == 1 {
                heatPad(heats[0]).padding(spacing)
            } else if heats.count == 2 {
                VStack(spacing: spacing) {
                    heatPad(heats[0])
                    heatPad(heats[1])
                }
                .padding(spacing)
            } else {
                let w = (geo.size.width - spacing * 3) / 2, h = (geo.size.height - spacing * 3) / 2
                LazyVGrid(columns: [GridItem(.fixed(w), spacing: spacing), GridItem(.fixed(w), spacing: spacing)],
                          spacing: spacing) {
                    ForEach(heats) { heat in heatPad(heat).frame(height: h) }
                    if heats.count == 3 { emptySlot.frame(height: h) }
                }
                .padding(spacing)
            }
        }
    }

    /// No race running: a START pad for starting by hand, or the wait for the starter.
    private var waitingPad: some View {
        TapPad(color: mode == .video ? .clear : .systemGreen) { timestamp in
            guard board.heats.isEmpty else { return }
            startByHand(at: timestamp)
        }
        .modifier(PadStyle(video: mode == .video, tint: .green))
        .overlay(
            VStack(spacing: 6) {
                Text("START").font(.system(size: 60, weight: .black))
                Text(link.peerLinked ? "or wait for the starter phone" : "races start here or from a linked starter phone")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundColor(mode == .video ? .white : .black.opacity(0.7))
            .allowsHitTesting(false)
        )
    }

    private func startByHand(at timestamp: TimeInterval) {
        board.start(at: Clock.continuousTime(forEventUptime: timestamp), number: nil, fromStarter: false)
    }

    private var emptySlot: some View {
        RoundedRectangle(cornerRadius: 20)
            .strokeBorder(Color.gray.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [6]))
            .overlay(Text("next race goes here").font(.caption).foregroundColor(.secondary))
    }

    private func heatPad(_ heat: HeatBoard.Heat) -> some View {
        let tint = Self.tints[(heat.number - 1) % Self.tints.count]
        return TapPad(color: mode == .video ? .clear : UIColor(tint)) { timestamp in
            board.tap(heat.id, uptime: timestamp)
        }
        .modifier(PadStyle(video: mode == .video, tint: tint))
        .overlay(alignment: .top) {
            VStack(spacing: 2) {
                Text("RACE \(heat.number)").font(.headline.weight(.black))
                TimelineView(.animation) { _ in
                    Text(formatTime(board.elapsed(heat)))
                        .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                if let last = heat.race.splits.last {
                    Text("\(heat.race.splits.count) · \(formatTime(last))")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                let said = [heat.race.title].compactMap { $0 } + (heat.race.racers ?? [])
                if !said.isEmpty {
                    Label(said.joined(separator: " · "), systemImage: "mic.fill")
                        .font(.caption.weight(.bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 8)
                }
            }
            .foregroundColor(mode == .video ? .white : .black.opacity(0.75))
            .shadow(color: mode == .video ? .black.opacity(0.6) : .clear, radius: 3)
            .padding(.top, 8)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 6) {
                if !heat.race.splits.isEmpty {
                    Button {
                        board.deleteLastFinish(heat.id)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.subheadline.weight(.bold))
                            .frame(width: 36, height: 32)
                            .background(Color.black.opacity(0.35))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }
                }
                // Hold, so a stray touch can't end a race.
                Text("Hold to stop")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Color.red.opacity(0.85))
                    .clipShape(Capsule())
                    .onLongPressGesture(minimumDuration: 0.6) {
                        board.stop(heat.id, keepEvenIfEmpty: camera.isRecording)
                    }
            }
            .padding(.bottom, 8)
        }
    }

    /// One recording covers every race on the water: it starts with the first race and stops with the last.
    private func updateFilming() {
        guard mode == .video else { return }
        if let first = board.heats.first {
            if !camera.isRecording, camera.status == .ready {
                filming = []
                camera.startRecording(raceID: first.id)
            }
            if camera.isRecording {
                for heat in board.heats where !filming.contains(where: { $0.id == heat.id }) {
                    filming.append((heat.id, heat.start))
                }
            }
        } else if camera.isRecording {
            let races = filming
            filming = []
            let line = finishLine
            // Each race gets its own short video, cut from the one recording.
            let archived = races.filter { timer.race(id: $0.id) != nil }
            let keep = archived.map { race in
                VideoRecorder.Keep(raceID: race.id, range: trimVideo
                    ? VideoTrim.window(start: race.start, finishes: timer.race(id: race.id)?.splits ?? []) : nil)
            }
            camera.stopRecording(keep: keep) { recordings in
                guard !archived.isEmpty else {
                    recordings.forEach { Store.deleteVideo($0.file) }
                    return
                }
                for recording in recordings {
                    guard let race = archived.first(where: { $0.id == recording.raceID }) else { continue }
                    timer.attachVideo(raceID: race.id, file: recording.file,
                                      start: recording.firstFrame - race.start, line: line)
                }
            }
        }
    }
}

/// Solid colour normally; see-through glass over the camera in Video mode.
private struct PadStyle: ViewModifier {
    let video: Bool
    let tint: Color

    func body(content: Content) -> some View {
        if video {
            content
                .liquidBackground(tint: tint, cornerRadius: 20)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            content.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}
