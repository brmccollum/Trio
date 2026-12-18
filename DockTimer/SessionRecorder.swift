import AVFoundation
import SwiftUI
import UIKit

// Labs: one long sound recording for a whole session on the dock, so no other recording app is needed
// (the phone lets only one app at a time have the microphone to itself).
//
// It is saved as it goes: the sound is written in short pieces, each a finished file, and the list of
// pieces is rewritten at every change. If the app dies, at most the piece being written is lost, and
// the recording picks itself up again when the app is next opened.

/// One session recording: a folder of short sound files and when each began.
struct SessionTape: Codable, Identifiable, Equatable {
    struct Piece: Codable, Equatable {
        var file: String
        var start: Date
        /// Seconds of sound. Nil while it is being written, or if the app died before it was finished.
        var length: Double?
    }

    var id = UUID()
    var startedAt: Date
    var endedAt: Date?
    var pieces: [Piece] = []

    static var home: URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    var folder: URL { Self.home.appendingPathComponent(id.uuidString, isDirectory: true) }
    func url(_ piece: Piece) -> URL { folder.appendingPathComponent(piece.file) }

    /// Seconds of sound kept.
    var length: Double { TapeTimeline(pieces: pieces).length }

    var label: String { startedAt.formatted(date: .abbreviated, time: .shortened) }

    func save() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: folder.appendingPathComponent("tape.json"), options: .atomic)
    }

    var bytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// The pieces laid end to end, and how a place in that joined sound maps to the time of day.
/// Pieces overlap a little where one hands over to the next (the overlap is dropped), and there are
/// holes where the app was closed (the holes are skipped, not played as silence).
struct TapeTimeline: Equatable, Codable {
    struct Span: Equatable, Codable {
        var file: String
        /// Where this piece begins in the joined sound, in seconds.
        var at: Double
        var start: Date
        var length: Double
    }

    private(set) var spans: [Span] = []
    var length: Double { spans.last.map { $0.at + $0.length } ?? 0 }

    init(pieces: [SessionTape.Piece]) {
        let good = pieces.filter { ($0.length ?? 0) > 0.2 }.sorted { $0.start < $1.start }
        for (index, piece) in good.enumerated() {
            var length = piece.length ?? 0
            if index + 1 < good.count {
                let untilNext = good[index + 1].start.timeIntervalSince(piece.start)
                if untilNext > 0.05 { length = min(length, untilNext) }
            }
            add(file: piece.file, start: piece.start, length: length)
        }
    }

    init() {}

    mutating func add(file: String, start: Date, length: Double) {
        spans.append(Span(file: file, at: self.length, start: start, length: length))
    }

    /// Where in the joined sound this moment is. In a hole: the start of the next piece.
    /// Nil before the recording began or after it ended.
    func position(of date: Date) -> Double? {
        guard let first = spans.first, let last = spans.last else { return nil }
        if date < first.start.addingTimeInterval(-1) { return nil }
        if date > last.start.addingTimeInterval(last.length + 1) { return nil }
        for span in spans {
            let into = date.timeIntervalSince(span.start)
            if into < 0 { return span.at }
            if into <= span.length { return span.at + into }
        }
        return length
    }

    /// The time of day at this place in the joined sound.
    func date(at position: Double) -> Date? {
        guard !spans.isEmpty else { return nil }
        let span = spans.last { $0.at <= position } ?? spans[0]
        let into = min(max(0, position - span.at), span.length)
        return span.start.addingTimeInterval(into)
    }
}

@MainActor
final class SessionRecorder: NSObject, ObservableObject {
    static let shared = SessionRecorder()

    /// How much sound goes in each file. A crash loses at most this much.
    static let pieceLength = 10.0
    private static let liveKey = "sessionTapeLive"

    /// The recording being made now.
    @Published private(set) var tape: SessionTape?
    /// Finished recordings, newest first.
    @Published private(set) var tapes: [SessionTape] = []
    @Published private(set) var problem: String?
    /// True when this recording was carried on after the app closed by itself.
    @Published private(set) var pickedUp = false

    private var recorder: AVAudioRecorder?
    private var recorderFile: String?
    private var turn: Timer?
    private var watching = false

    var isRecording: Bool { tape != nil }

    // MARK: Start and stop

    func start() {
        guard tape == nil else { return }
        problem = nil
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            Task { @MainActor in
                guard granted else {
                    self.problem = "Dock Timer isn't allowed to use the microphone (Settings > Dock Timer)."
                    return
                }
                guard self.tape == nil else { return }
                let tape = SessionTape(startedAt: Date())
                tape.save()
                self.pickedUp = false
                self.run(tape)
            }
        }
    }

    func stop() {
        guard var tape else { return }
        CrashLog.note("session stop")
        turn?.invalidate()
        turn = nil
        closePiece(in: &tape)
        tape.endedAt = Date()
        tape.save()
        UserDefaults.standard.removeObject(forKey: Self.liveKey)
        self.tape = nil
        tapes.insert(tape, at: 0)
        MacSender.shared.syncAgain()
    }

    /// Called once at launch: lists what is saved, and carries on a recording the app died in the middle of.
    func wake() {
        guard !watching else { return }
        watch()
        var found: [SessionTape] = []
        let folders = (try? FileManager.default.contentsOfDirectory(at: SessionTape.home, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("tape.json")),
                  var tape = try? JSONDecoder().decode(SessionTape.self, from: data) else { continue }
            if Self.mend(&tape) { tape.save() }
            found.append(tape)
        }
        found.sort { $0.startedAt > $1.startedAt }
        let live = UserDefaults.standard.string(forKey: Self.liveKey)
        if let live, let index = found.firstIndex(where: { $0.id.uuidString == live }) {
            var cut = found.remove(at: index)
            let lastSound = cut.pieces.last.map { $0.start.addingTimeInterval($0.length ?? 0) } ?? cut.startedAt
            if Date().timeIntervalSince(lastSound) < 2 * 3600,
               AVAudioSession.sharedInstance().recordPermission == .granted {
                CrashLog.note("session picked up")
                cut.endedAt = nil
                pickedUp = true
                run(cut)
            } else {
                found.insert(cut, at: index)
                UserDefaults.standard.removeObject(forKey: Self.liveKey)
            }
        }
        tapes = found
    }

    func delete(_ tape: SessionTape) {
        guard tape.id != self.tape?.id else { return }
        try? FileManager.default.removeItem(at: tape.folder)
        TapeJoin.forget(tape)
        tapes.removeAll { $0.id == tape.id }
    }

    /// The recording as it stands, for review while it is still running.
    func snapshot(_ id: UUID) -> SessionTape? {
        if let tape, tape.id == id { return tape }
        return tapes.first { $0.id == id }
    }

    // MARK: Pieces

    private func run(_ tape: SessionTape) {
        var tape = tape
        UserDefaults.standard.set(tape.id.uuidString, forKey: Self.liveKey)
        CrashLog.note("session run")
        nextPiece(in: &tape)
        self.tape = tape
        turn?.invalidate()
        turn = Timer.scheduledTimer(withTimeInterval: Self.pieceLength, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.turnOver() }
        }
    }

    /// Starts the next file, then finishes the one before, so nothing is missed between them.
    private func turnOver() {
        guard var tape else { return }
        let old = recorder
        let oldFile = recorderFile
        recorder = nil
        recorderFile = nil
        nextPiece(in: &tape)
        if recorder == nil, let old {
            // The phone would not run two at once: finish the old one first and try again.
            finish(old, file: oldFile, in: &tape)
            nextPiece(in: &tape)
        } else if let old {
            finish(old, file: oldFile, in: &tape)
        }
        tape.save()
        self.tape = tape
    }

    private func nextPiece(in tape: inout SessionTape) {
        do {
            try AudioShare.record()
            let name = String(format: "%05d.m4a", tape.pieces.count + 1)
            try FileManager.default.createDirectory(at: tape.folder, withIntermediateDirectories: true)
            let recorder = try AVAudioRecorder(url: tape.folder.appendingPathComponent(name), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
            ])
            guard recorder.record() else {
                problem = "The microphone is busy. Recording carries on when it is free."
                return
            }
            self.recorder = recorder
            recorderFile = name
            tape.pieces.append(.init(file: name, start: Date(), length: nil))
            tape.save()
            problem = nil
        } catch {
            problem = "Recording could not start: \(error.localizedDescription)"
        }
    }

    private func closePiece(in tape: inout SessionTape) {
        guard let recorder else { return }
        finish(recorder, file: recorderFile, in: &tape)
        self.recorder = nil
        recorderFile = nil
    }

    private func finish(_ recorder: AVAudioRecorder, file: String?, in tape: inout SessionTape) {
        let length = recorder.currentTime
        recorder.stop()
        if let file, let index = tape.pieces.lastIndex(where: { $0.file == file }) {
            tape.pieces[index].length = length
        }
    }

    /// Fills in the length of any piece left unfinished (0 if the file can't be played). True if it changed anything.
    private static func mend(_ tape: inout SessionTape) -> Bool {
        var changed = false
        for index in tape.pieces.indices where tape.pieces[index].length == nil {
            let player = try? AVAudioPlayer(contentsOf: tape.url(tape.pieces[index]))
            tape.pieces[index].length = player?.duration ?? 0
            changed = true
        }
        if tape.endedAt == nil {
            tape.endedAt = tape.pieces.last.map { $0.start.addingTimeInterval($0.length ?? 0) } ?? tape.startedAt
            changed = true
        }
        return changed
    }

    // MARK: Leaving the app, phone calls

    private func watch() {
        guard !watching else { return }
        watching = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rest() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.carryOn() }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            Task { @MainActor in
                if raw == AVAudioSession.InterruptionType.began.rawValue { self?.rest() } else { self?.carryOn() }
            }
        }
    }

    /// The phone is about to take the microphone away: finish the file so what is recorded is safe.
    private func rest() {
        guard var tape, recorder != nil else { return }
        CrashLog.note("session rest")
        closePiece(in: &tape)
        tape.save()
        self.tape = tape
    }

    private func carryOn() {
        guard var tape, recorder?.isRecording != true else { return }
        CrashLog.note("session carry on")
        closePiece(in: &tape)
        nextPiece(in: &tape)
        tape.save()
        self.tape = tape
    }
}

// MARK: - On the main screen and in Labs

/// One line on the timer: start a session recording, or see that one is running.
struct SessionLine: View {
    @ObservedObject private var recorder = SessionRecorder.shared
    @State private var askStop = false

    var body: some View {
        HStack(spacing: 8) {
            if let tape = recorder.tape {
                Button {
                    askStop = true
                } label: {
                    TimelineView(.periodic(from: .now, by: 1)) { now in
                        Label("Recording sound  \(SessionClock.text(now.date.timeIntervalSince(tape.startedAt)))",
                              systemImage: "record.circle.fill")
                            .monospacedDigit()
                    }
                    .foregroundColor(.red)
                }
                .accessibilityIdentifier("sessionStop")
                .confirmationDialog("Stop the session recording?", isPresented: $askStop, titleVisibility: .visible) {
                    Button("Stop recording", role: .destructive) { recorder.stop() }
                    Button("Keep recording", role: .cancel) {}
                }
            } else {
                Button {
                    recorder.start()
                } label: {
                    Label("Record this session's sound", systemImage: "mic.circle")
                }
                .accessibilityIdentifier("sessionStart")
            }
            Spacer(minLength: 0)
        }
        .font(.footnote.weight(.semibold))
        if let problem = recorder.problem {
            Text(problem).font(.footnote).foregroundColor(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if recorder.pickedUp, recorder.isRecording {
            Text("The recording picked up again after the app closed.")
                .font(.footnote).foregroundColor(.green)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

enum SessionClock {
    static func text(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The Labs rows: the switch, start/stop, and the list of recordings.
struct SessionLabsRows: View {
    @ObservedObject var timer: RaceTimer
    @ObservedObject private var recorder = SessionRecorder.shared
    @AppStorage("labsSession") private var on = false

    var body: some View {
        Section {
            Toggle("Session recording", isOn: $on)
            if on || recorder.isRecording {
                if recorder.isRecording {
                    Button(role: .destructive) {
                        recorder.stop()
                    } label: {
                        Label("Stop recording", systemImage: "stop.circle")
                    }
                } else {
                    Button {
                        recorder.start()
                    } label: {
                        Label("Start recording", systemImage: "record.circle")
                    }
                }
            }
            NavigationLink {
                SessionList(timer: timer)
            } label: {
                Label("Recordings", systemImage: "waveform")
            }
        } header: {
            Text("Session sound")
        } footer: {
            Text("One long sound recording for the whole time on the dock, made by Dock Timer itself, so you don't need another recording app running. It is saved every \(Int(SessionRecorder.pieceLength)) seconds; if the app closes by itself the recording carries on when you open it again. Start it here or from the line on the timer. Each race's start is marked in the recording.")
        }
    }
}

struct SessionList: View {
    @ObservedObject var timer: RaceTimer
    @ObservedObject private var recorder = SessionRecorder.shared

    var body: some View {
        List {
            if let tape = recorder.tape {
                Section("Recording now") {
                    NavigationLink {
                        SessionReview(tapeID: tape.id, timer: timer)
                    } label: {
                        Text(tape.label)
                    }
                }
            }
            Section {
                ForEach(recorder.tapes) { tape in
                    NavigationLink {
                        SessionReview(tapeID: tape.id, timer: timer)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(tape.label).font(.headline)
                            Text("\(SessionClock.text(tape.length)) · \(ByteCountFormatter.string(fromByteCount: tape.bytes, countStyle: .file))")
                                .font(.subheadline).foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { rows in
                    for tape in rows.map({ recorder.tapes[$0] }) { recorder.delete(tape) }
                }
            } footer: {
                Text(recorder.tapes.isEmpty ? "No recordings yet." : "Swipe a recording left to delete it.")
            }
        }
        .navigationTitle("Session recordings")
    }
}

// MARK: - Joining the pieces

@MainActor
enum TapeJoin {
    /// Joins the finished pieces into one sound, in order, leaving out overlaps and holes.
    static func build(_ tape: SessionTape) async -> (AVMutableComposition, TapeTimeline) {
        let plan = TapeTimeline(pieces: tape.pieces)
        let composition = AVMutableComposition()
        var built = TapeTimeline()
        if let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            for span in plan.spans {
                let asset = AVURLAsset(url: tape.folder.appendingPathComponent(span.file))
                guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                      let whole = try? await asset.load(.duration) else { continue }
                let length = min(span.length, whole.seconds)
                guard length > 0.05 else { continue }
                let range = CMTimeRange(start: .zero, duration: CMTime(seconds: length, preferredTimescale: 44_100))
                do {
                    try track.insertTimeRange(range, of: source, at: composition.duration)
                    built.add(file: span.file, start: span.start, length: range.duration.seconds)
                } catch {
                    continue
                }
            }
        }
        return (composition, built)
    }

    /// Writes the joined sound as one file, at the size it was recorded at. The sound is decoded and
    /// encoded again so every second lands exactly where the timeline says (copying the pieces across
    /// untouched adds a few hundredths of a second at every join, which adds up over an hour).
    static func write(_ composition: AVMutableComposition, to url: URL) async -> Bool {
        try? FileManager.default.removeItem(at: url)
        if await encode(composition, to: url) { return true }
        try? FileManager.default.removeItem(at: url)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else { return false }
        export.outputURL = url
        export.outputFileType = .m4a
        await export.export()
        return export.status == .completed
    }

    private static func encode(_ composition: AVMutableComposition, to url: URL) async -> Bool {
        guard let track = composition.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: composition),
              let writer = try? AVAssetWriter(outputURL: url, fileType: .m4a) else { return false }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { return false }
        reader.add(output)
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        let queue = DispatchQueue(label: "DockTimer.sessionJoin", qos: .utility)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer(), input.append(buffer) { continue }
                    input.markAsFinished()
                    done.resume()
                    return
                }
            }
        }
        await writer.finishWriting()
        return writer.status == .completed && reader.status == .completed
    }

    private static var cache: URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SessionsJoined", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A finished recording as one file (made once and kept), with how its seconds map to the time of day.
    static func whole(_ tape: SessionTape) async -> (file: URL, timeline: TapeTimeline)? {
        let file = cache.appendingPathComponent(tape.id.uuidString + ".m4a")
        let map = cache.appendingPathComponent(tape.id.uuidString + ".json")
        if FileManager.default.fileExists(atPath: file.path), let data = try? Data(contentsOf: map),
           let timeline = try? JSONDecoder().decode(TapeTimeline.self, from: data) {
            return (file, timeline)
        }
        let (composition, timeline) = await build(tape)
        guard timeline.length > 0, await write(composition, to: file),
              let data = try? JSONEncoder().encode(timeline) else { return nil }
        try? data.write(to: map, options: .atomic)
        return (file, timeline)
    }

    static func forget(_ tape: SessionTape) {
        try? FileManager.default.removeItem(at: cache.appendingPathComponent(tape.id.uuidString + ".m4a"))
        try? FileManager.default.removeItem(at: cache.appendingPathComponent(tape.id.uuidString + ".json"))
    }

    /// What goes to the paired Mac for each finished recording: the sound as one file, and a small file
    /// saying when it began and where each race starts in it.
    static func forMac(_ tapes: [SessionTape], races: [Race]) async -> [MacSender.Extra] {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd_HHmmss"
        var extras: [MacSender.Extra] = []
        for tape in tapes {
            guard let (file, timeline) = await whole(tape) else { continue }
            let name = "session_\(stamp.string(from: tape.startedAt))_\(tape.id.uuidString.prefix(8))"
            let starts: [[String: Any]] = races.compactMap { race in
                guard let at = timeline.position(of: race.startedAt) else { return nil }
                return ["race": race.label, "secondsIntoSound": at, "startedAtUnix": race.startedAt.timeIntervalSince1970,
                        "raceFiles": "\(stamp.string(from: race.startedAt))_\(race.id.uuidString.prefix(8))"]
            }
            .sorted { ($0["secondsIntoSound"] as? Double ?? 0) < ($1["secondsIntoSound"] as? Double ?? 0) }
            let details: [String: Any] = [
                "savedAs": name + ".m4a",
                "startedAtUnix": tape.startedAt.timeIntervalSince1970,
                "seconds": timeline.length,
                // Where the sound was not continuous (the app was closed): each stretch and when it began.
                "stretches": timeline.spans.map { ["secondsIntoSound": $0.at, "startedAtUnix": $0.start.timeIntervalSince1970, "seconds": $0.length] },
                "raceStarts": starts,
            ]
            let data = (try? JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            extras.append(.init(name: name, sound: file, details: data))
        }
        return extras
    }
}

// MARK: - Review

@MainActor
final class TapePlayer: ObservableObject {
    @Published private(set) var timeline = TapeTimeline()
    @Published private(set) var loading = true
    @Published var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var shareFile: URL?
    @Published private(set) var exporting = false

    private let player = AVPlayer()
    private var observer: Any?
    private var composition: AVMutableComposition?
    private var dragging = false

    func load(_ tape: SessionTape) async {
        let (composition, built) = await TapeJoin.build(tape)
        self.composition = composition
        timeline = built
        player.replaceCurrentItem(with: AVPlayerItem(asset: composition))
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] time in
                Task { @MainActor in
                    guard let self, !self.dragging else { return }
                    self.position = time.seconds.isFinite ? time.seconds : 0
                    if self.playing, self.position >= self.timeline.length - 0.05 { self.pause() }
                }
            }
        }
        loading = false
    }

    func toggle() {
        if playing {
            pause()
        } else {
            AudioShare.play()
            if position >= timeline.length - 0.1 { seek(0) }
            player.play()
            playing = true
        }
    }

    func pause() {
        player.pause()
        playing = false
    }

    func seek(_ seconds: Double) {
        let target = min(max(0, seconds), timeline.length)
        position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 44_100), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func drag(_ active: Bool) {
        dragging = active
        if !active { seek(position) }
    }

    func playFrom(_ seconds: Double) {
        seek(seconds)
        if !playing { toggle() }
    }

    /// Writes the whole recording as one file that can be shared.
    func makeShareFile(named name: String) async {
        guard let composition, !exporting else { return }
        exporting = true
        defer { exporting = false }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".m4a")
        if await TapeJoin.write(composition, to: url) { shareFile = url }
    }

    func close() {
        pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
    }
}

struct SessionReview: View {
    let tapeID: UUID
    @ObservedObject var timer: RaceTimer
    @StateObject private var player = TapePlayer()
    @State private var tape: SessionTape?

    private struct Mark: Identifiable {
        let id: UUID
        let label: String
        let at: Double
    }

    private var marks: [Mark] {
        let races = (timer.current.map { [$0] } ?? []) + timer.history
        return races.compactMap { race in
            player.timeline.position(of: race.startedAt).map { Mark(id: race.id, label: race.label, at: $0) }
        }
        .sorted { $0.at < $1.at }
    }

    var body: some View {
        List {
            if player.loading {
                Section { ProgressView("Putting the recording together…") }
            } else if player.timeline.length <= 0 {
                Section { Text("Nothing was saved in this recording yet.") }
            } else {
                Section {
                    VStack(spacing: 10) {
                        if let now = player.timeline.date(at: player.position) {
                            Text(now.formatted(date: .omitted, time: .standard))
                                .font(.title2.monospacedDigit().weight(.semibold))
                        }
                        Slider(value: $player.position, in: 0...max(1, player.timeline.length)) { player.drag($0) }
                            .accessibilityIdentifier("sessionSlider")
                        HStack {
                            Text(SessionClock.text(player.position))
                            Spacer()
                            Text(SessionClock.text(player.timeline.length))
                        }
                        .font(.footnote.monospacedDigit()).foregroundColor(.secondary)
                        HStack(spacing: 28) {
                            Button { player.seek(player.position - 15) } label: {
                                Image(systemName: "gobackward.15").font(.title)
                            }
                            Button { player.toggle() } label: {
                                Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 56))
                            }
                            .accessibilityIdentifier("sessionPlay")
                            Button { player.seek(player.position + 15) } label: {
                                Image(systemName: "goforward.15").font(.title)
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    ForEach(marks) { mark in
                        Button {
                            // A few seconds before the start, to hear the call.
                            player.playFrom(mark.at - 5)
                        } label: {
                            HStack {
                                Label(mark.label, systemImage: "flag.checkered")
                                Spacer()
                                Text(SessionClock.text(mark.at)).monospacedDigit().foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Race starts in this recording")
                } footer: {
                    Text(marks.isEmpty ? "No races were started while this was recording."
                         : "Tap a race to listen from five seconds before its start.")
                }
                Section {
                    if let file = player.shareFile {
                        ShareLink(item: file) { Label("Share the recording", systemImage: "square.and.arrow.up") }
                    } else if player.exporting {
                        ProgressView("Making one file…")
                    } else {
                        Button {
                            Task { await player.makeShareFile(named: "Dock Timer session " + stamp) }
                        } label: {
                            Label("Make one file to share", systemImage: "doc.badge.plus")
                        }
                    }
                }
            }
        }
        .navigationTitle(tape?.label ?? "Recording")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            tape = SessionRecorder.shared.snapshot(tapeID)
            if let tape { await player.load(tape) }
        }
        .onDisappear { player.close() }
    }

    private var stamp: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HHmm"
        return format.string(from: tape?.startedAt ?? Date())
    }
}
