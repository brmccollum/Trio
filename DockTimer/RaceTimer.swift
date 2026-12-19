import Foundation

/// One timed race: when it started and every finish tap, in seconds from the start.
struct Race: Identifiable, Codable, Equatable {
    var id = UUID()
    var startedAt: Date
    var splits: [Double]
    /// Video mode only: the finish-line movie's file name in Documents/Videos,
    /// and the race time of its first frame. Absent for stopwatch races.
    var video: String?
    var videoStart: Double?
    /// Where the finish line was drawn on that video.
    var line: FinishLine?
    /// Total correction applied to the start after the race (seconds added to every time).
    var startAdjust: Double?
    /// True when the start came from the starter phone at the start line.
    var linkedStart: Bool?
    /// True when the clock was started (or corrected) by hearing "go" on the radio.
    var heardGo: Bool?
    /// How much later than the heard "go" START was tapped by hand, in seconds (nil if not tapped).
    var goCorrection: Double?
    /// The radio sound around the "go" (file in Documents/Sounds), and where in it the "go" begins.
    var goSound: String?
    var goSoundOffset: Double?
    /// The word was recognised but its exact start wasn't found; the start is an estimate.
    var goEstimated: Bool?
    /// Race time of the first moment of the saved radio sound. Moves with every start correction,
    /// so the sound always lines up with the race clock.
    var goSoundStart: Double?
    /// Where START was tapped by hand, as a time in the radio clip (kept even if the start is moved).
    var goTapClipTime: Double?
    /// The finishes exactly as tapped, kept at STOP (moved with the start), for Labs timing stats.
    var tappedSplits: [Double]?
    /// Labs: paddler names by place.
    var names: [String]?
    /// Labs voice notes: what the race was called out loud ("Race 3"), the roster names said during it,
    /// and the last of what the phone heard.
    var title: String?
    var racers: [String]?
    var heardNotes: String?
    /// The sound of the race (file in Documents/Sounds), and the race time of its first moment.
    var sound: String?
    var soundStart: Double?
    /// Labs tagging: the start as a Unix time (moves with start corrections), and which clock set it.
    var startUTC: Double?
    var clockSource: String?
    /// Labs tagging: where the race was timed.
    var latitude: Double?
    var longitude: Double?
    var locationAccuracy: Double?
    var altitude: Double?
    /// Labs: where the starter phone was (start line), when it shared GPS.
    var startLineLatitude: Double?
    var startLineLongitude: Double?
    var startLineAccuracy: Double?
}

extension Race {
    /// Each finish with its paddler's name ("" when not named), so a name stays with its time
    /// when finishes are moved, added or deleted.
    var namedFinishes: [(time: Double, name: String)] {
        let names = ledgerNames
        return splits.enumerated().map { ($0.element, names[$0.offset]) }
    }

    /// The name beside each finish: the one put there by hand, otherwise the names said out loud during
    /// the race (voice notes), in the order they were said.
    var ledgerNames: [String] {
        let given = splits.indices.map(nameAt)
        var said = (racers ?? []).filter { !given.contains($0) }
        return given.map { $0.isEmpty && !said.isEmpty ? said.removeFirst() : $0 }
    }

    func nameAt(_ index: Int) -> String {
        guard let names, names.indices.contains(index) else { return "" }
        return names[index]
    }

    /// Stores finishes in time order. Returns where the finish at `index` (before sorting) ended up.
    @discardableResult
    mutating func setFinishes(_ finishes: [(time: Double, name: String)], placeOf index: Int?) -> Int? {
        let order = finishes.indices.sorted { finishes[$0].time < finishes[$1].time }
        splits = order.map { finishes[$0].time }
        if names != nil || finishes.contains(where: { !$0.name.isEmpty }) { names = order.map { finishes[$0].name } }
        return index.flatMap { order.firstIndex(of: $0) }
    }

    /// The name to list a race by: its spoken title if it has one, then when it started.
    var label: String {
        let when = startedAt.formatted(date: .abbreviated, time: .shortened)
        return title.map { "\($0) · \(when)" } ?? when
    }

    /// For each finish, how much later (+) or earlier (−) it was tapped than where it is now, in seconds.
    /// Nil for a finish with no tap of its own (added from the video, or the race is older than this).
    var tapOffsets: [Double?] {
        guard var unused = tappedSplits else { return splits.map { _ in nil } }
        return splits.map { final in
            guard let best = unused.enumerated().min(by: { abs($0.element - final) < abs($1.element - final) }),
                  abs(best.element - final) < 0.75 else { return nil }
            unused.remove(at: best.offset)
            return best.element - final
        }
    }
}

enum Clock {
    /// Same timebase as UITouch.timestamp (pauses while the phone sleeps).
    static func uptime() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
    }

    /// Keeps counting while the phone sleeps, and ignores wall-clock changes.
    static func continuous() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
    }

    /// Converts the hardware timestamp of a touch into the continuous timebase,
    /// so the time recorded is when the finger landed, not when the app got round to handling it.
    static func continuousTime(forEventUptime t: TimeInterval) -> Double {
        continuous() - (uptime() - t)
    }
}

func formatCentiseconds(_ cs: Int) -> String {
    String(format: "%d:%02d.%02d", cs / 6000, (cs / 100) % 60, cs % 100)
}

func centiseconds(_ t: Double) -> Int {
    Int((max(0, t) * 100).rounded(.down))
}

func formatTime(_ t: Double) -> String {
    formatCentiseconds(centiseconds(t))
}

/// Thousandths, for frame-by-frame review (one 240 fps frame is about 4 ms).
func formatPrecise(_ t: Double) -> String {
    let ms = Int((max(0, t) * 1000).rounded(.down))
    return String(format: "%d:%02d.%03d", ms / 60000, (ms / 1000) % 60, ms % 1000)
}

/// When something still running was last saved, on both clocks, so it can be picked up after the app
/// is closed, crashes, or the phone restarts.
struct LiveStamp: Codable {
    var continuous = Clock.continuous()
    var wall = Date().timeIntervalSince1970

    /// Where a start saved as `start` (continuous clock) is on the continuous clock now.
    /// Nil if it began more than 6 hours ago, which is not a race still on the water.
    func restore(_ start: Double) -> Double? {
        let now = Clock.continuous(), wallNow = Date().timeIntervalSince1970
        // The continuous clock begins again when the phone restarts; then the wall clock carries it over.
        let sameBoot = now >= continuous && abs((now - continuous) - (wallNow - wall)) < 2
        let restored = sameBoot ? start : now - (wallNow - (wall - (continuous - start)))
        return (0...6 * 3600).contains(now - restored) ? restored : nil
    }
}

final class RaceTimer: ObservableObject {
    enum Phase { case idle, running, stopped }

    /// Taps this soon after the start are treated as part of the start (e.g. two fingers landing together).
    static let startGuard = 1.0

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var current: Race?
    @Published private(set) var history: [Race] = []
    /// True when the running race was picked up after the app closed or crashed mid-race.
    @Published private(set) var recovered = false

    private struct Live: Codable {
        var race: Race
        var start: Double
        var stamp = LiveStamp()
    }
    private static let liveKey = "liveRace"

    /// Continuous-clock time of the start tap; the camera uses it to place its frames on the race clock.
    private(set) var startTime = 0.0
    private var stoppedElapsed = 0.0
    /// The START tap of the current race, if it was started by hand (to report how late it was).
    private var tapStart: Double?

    init() {
        history = Store.load()
        // A race that was running when the app last closed carries on from its real start.
        guard let data = UserDefaults.standard.data(forKey: Self.liveKey),
              let live = try? JSONDecoder().decode(Live.self, from: data) else { return }
        guard let start = live.stamp.restore(live.start) else {
            UserDefaults.standard.removeObject(forKey: Self.liveKey)
            return
        }
        // Its finishes so far were also saved with the finished races; it is not finished yet.
        history.removeAll { $0.id == live.race.id }
        current = live.race
        startTime = start
        phase = .running
        recovered = true
        save()
    }

    /// Handles a touch-down or key press. `eventUptime` is the hardware event timestamp.
    func tap(eventUptime: TimeInterval) {
        let t = Clock.continuousTime(forEventUptime: eventUptime)
        switch phase {
        case .idle:
            startTime = t
            tapStart = t
            current = Race(startedAt: Date(), splits: [])
            phase = .running
            recovered = false
            save()
        case .running:
            let split = t - startTime
            guard split >= Self.startGuard else { return }
            current?.splits.append(split)
            save()
        case .stopped:
            break
        }
    }

    /// A finish timed somewhere else (the Apple Watch), already on this phone's continuous clock.
    func finish(at t: Double) {
        guard phase == .running, t - startTime >= Self.startGuard else { return }
        current?.splits.append(t - startTime)
        current?.splits.sort()
        save()
    }

    /// A start from the starter phone, or from hearing "go" on the radio, already on this phone's
    /// continuous clock. Returns true if it began a new race (so video mode should start filming).
    @discardableResult
    func remoteStart(at start: Double, heardGo: Bool = false, estimated: Bool = false, linked: Bool = true) -> Bool {
        switch phase {
        case .idle:
            startTime = start
            tapStart = nil
            current = Race(startedAt: Date().addingTimeInterval(start - Clock.continuous()), splits: [],
                           linkedStart: heardGo || !linked ? nil : true, heardGo: heardGo ? true : nil,
                           goEstimated: estimated ? true : nil)
            phase = .running
            recovered = false
            save()
            return true
        case .running:
            // Already running (START tapped by hand, or a first guess at the "go"): this time is better.
            guard var race = current, abs(start - startTime) < 10 else { return false }
            let shift = startTime - start
            startTime = start
            race.splits = race.splits.map { $0 + shift }
            race.goSoundStart = race.goSoundStart.map { $0 + shift }
            race.soundStart = race.soundStart.map { $0 + shift }
            race.startUTC = race.startUTC.map { $0 - shift }
            if heardGo {
                race.heardGo = true
                race.goEstimated = estimated ? true : nil
                if let tapStart { race.goCorrection = tapStart - start }
            } else {
                race.linkedStart = true
            }
            current = race
            save()
            return false
        case .stopped:
            return false
        }
    }

    /// Throws away the race in progress (a false start called from the start line).
    func discardCurrent() {
        current = nil
        phase = .idle
        save()
    }

    /// Corrects a race's start after the fact. `delta` > 0 means the real start was earlier than
    /// the START tap (tapped late, e.g. on a radio "go"), so every time gets longer by `delta`.
    func adjustStart(raceID: UUID, by delta: Double) {
        if current?.id == raceID {
            startTime -= delta
            if phase == .stopped { stoppedElapsed += delta }
        }
        update(raceID) { race in
            race.splits = race.splits.map { $0 + delta }
            race.videoStart = race.videoStart.map { $0 + delta }
            race.goSoundStart = race.goSoundStart.map { $0 + delta }
            race.soundStart = race.soundStart.map { $0 + delta }
            race.tappedSplits = race.tappedSplits.map { taps in taps.map { $0 + delta } }
            race.startUTC = race.startUTC.map { $0 - delta }
            race.startAdjust = (race.startAdjust ?? 0) + delta
        }
    }

    func stop() {
        guard phase == .running else { return }
        stoppedElapsed = Clock.continuous() - startTime
        phase = .stopped
        current?.tappedSplits = current?.splits
        // Names said during the race go onto the finishes, in the order they were said.
        if let names = current?.ledgerNames, names.contains(where: { !$0.isEmpty }) { current?.names = names }
        // STOP is when the race goes into History. It stays on screen as well (`current`), and every
        // change made to it from here on is made to the filed race too (`update`, `mirror`).
        if let race = current {
            history.removeAll { $0.id == race.id }
            history.insert(race, at: 0)
        }
        save()
    }

    /// Clears the stopped race off the screen, ready for the next start. It was filed in History at STOP;
    /// only an accidental START-then-STOP (nothing worth keeping) is taken back out.
    /// `keepEmpty` keeps a race with no finishes yet, because its video is still being saved.
    func reset(keepEmpty: Bool = false) {
        if let race = current {
            let keep = keeps(race) || keepEmpty
            if let index = history.firstIndex(where: { $0.id == race.id }) {
                if keep { history[index] = race } else { history.remove(at: index) }
            } else if keep {
                history.insert(race, at: 0)
            }
        }
        current = nil
        phase = .idle
        save()
    }

    /// Every race there is, newest first: the one on screen and the filed ones, each once.
    var everyRace: [Race] {
        guard let race = current, !history.contains(where: { $0.id == race.id }) else { return history }
        return [race] + history
    }

    /// Copies the race on screen over its filed copy, after a change made straight to `current`.
    private func mirror() {
        guard let race = current, let index = history.firstIndex(where: { $0.id == race.id }) else { return }
        history[index] = race
    }

    func elapsed() -> Double {
        switch phase {
        case .idle: return 0
        case .running: return Clock.continuous() - startTime
        case .stopped: return stoppedElapsed
        }
    }

    func deleteSplits(at indexes: IndexSet) {
        guard var race = current else { return }
        for i in indexes.sorted(by: >) where race.splits.indices.contains(i) {
            race.splits.remove(at: i)
            if let names = race.names, names.indices.contains(i) { race.names?.remove(at: i) }
        }
        current = race
        mirror()
        save()
    }

    /// Files a finished race (from the Labs multi-race board) into History.
    func archive(_ race: Race) {
        history.insert(race, at: 0)
        save()
    }

    func deleteRaces(ids: [UUID]) {
        // Several races can share one video (multi-race filming); keep it while any still uses it.
        // The stopped race on screen is in History too; deleting it there clears the screen.
        if let race = current, ids.contains(race.id), phase == .stopped {
            current = nil
            phase = .idle
        }
        let remaining = history.filter { !ids.contains($0.id) } + (current.map { [$0] } ?? [])
        for race in history where ids.contains(race.id) {
            if let video = race.video, !remaining.contains(where: { $0.video == video }) { Store.deleteVideo(video) }
            if let sound = race.goSound { try? FileManager.default.removeItem(at: Store.soundURL(sound)) }
            if let sound = race.sound { try? FileManager.default.removeItem(at: Store.soundURL(sound)) }
        }
        history.removeAll { ids.contains($0.id) }
        save()
    }

    /// Deletes one video file and takes it off every race that used it (History > Video storage).
    /// The races keep their times; a race left with nothing at all (no finishes, no notes) goes too.
    func deleteVideo(file: String) {
        guard current?.video != file else { return }
        for i in history.indices where history[i].video == file {
            history[i].video = nil
            history[i].videoStart = nil
        }
        Store.deleteVideo(file)
        let empty = history.filter { !$0.isWorthKeeping }.map(\.id)
        if empty.isEmpty { save() } else { deleteRaces(ids: empty) }
    }

    // MARK: Video mode

    func race(id: UUID) -> Race? {
        current?.id == id ? current : history.first { $0.id == id }
    }

    /// Applies a change to the race with this id, whether it is the current race or in history.
    @discardableResult
    private func update(_ id: UUID, _ change: (inout Race) -> Void) -> Bool {
        // A stopped race is both on screen and filed: change it once and keep the two the same.
        let filed = history.firstIndex { $0.id == id }
        if var race = current, race.id == id {
            change(&race)
            current = race
            if let filed { history[filed] = race }
        } else if let filed {
            change(&history[filed])
        } else {
            return false
        }
        save()
        return true
    }

    func attachVideo(raceID: UUID, file: String, start: Double, line: FinishLine) {
        let found = update(raceID) {
            $0.video = file
            $0.videoStart = start
            $0.line = line
        }
        // The race was reset away before the video finished saving; don't leave the file behind.
        if !found { Store.deleteVideo(file) }
    }

    /// Points a race at a shorter copy of its video (cut down to the finishes).
    func replaceVideo(raceID: UUID, file: String, start: Double) {
        update(raceID) {
            $0.video = file
            $0.videoStart = start
        }
    }

    /// Cuts every saved race video down to its finishes (History > Video storage). A recording shared by
    /// several races (multi-race) becomes one short video per race. Videos of races with no finishes,
    /// and the race on screen, are left alone.
    /// `only` limits it to those video files; `progress` is told (done, total) before each file.
    @MainActor
    func trimSavedVideos(only: Set<String>? = nil, progress: (Int, Int) -> Void = { _, _ in }) async {
        let files = Set(history.compactMap(\.video)).subtracting([current?.video].compactMap { $0 })
            .filter { file in only?.contains(file) ?? true }
            .filter { file in !file.hasSuffix("-finish.mov") }
            .sorted()
        for (index, file) in files.enumerated() {
            progress(index, files.count)
            let races = history.filter { $0.video == file }
            guard races.allSatisfy({ !$0.splits.isEmpty }) else { continue }
            var wholeNeeded = false
            for race in races {
                let start = race.videoStart ?? 0
                let name = "\(race.id.uuidString)-finish.mov"
                guard name != file, let window = VideoTrim.window(start: -start, finishes: race.splits),
                      let shift = await VideoTrim.cut(source: Store.videoURL(file), from: window.lowerBound,
                                                      to: window.upperBound, output: Store.videoURL(name)) else {
                    wholeNeeded = true
                    continue
                }
                // The start may have been adjusted while the cut ran; move from where it is now.
                replaceVideo(raceID: race.id, file: name, start: (self.race(id: race.id)?.videoStart ?? start) + shift)
            }
            if !wholeNeeded { Store.deleteVideo(file) }
        }
    }

    /// Moves one finish to a new time (picked from a video frame). Returns its place afterwards,
    /// because moving a finish past another one re-orders them.
    @discardableResult
    func setSplit(raceID: UUID, index: Int, to time: Double) -> Int? {
        var place: Int?
        update(raceID) { race in
            guard race.splits.indices.contains(index) else { return }
            var finishes = race.namedFinishes
            finishes[index].time = time
            place = race.setFinishes(finishes, placeOf: index)
        }
        return place
    }

    /// Adds a finish the taps missed. Returns its place.
    @discardableResult
    func addSplit(raceID: UUID, time: Double) -> Int? {
        var place: Int?
        update(raceID) { race in
            let finishes = race.namedFinishes + [(time, "")]
            place = race.setFinishes(finishes, placeOf: finishes.count - 1)
        }
        return place
    }

    func attachGoSound(raceID: UUID, file: String, offset: Double, clipStart: Double) {
        let found = update(raceID) {
            $0.goSound = file
            $0.goSoundOffset = offset
            $0.goSoundStart = clipStart
            $0.goTapClipTime = $0.goCorrection.map { offset + $0 }
        }
        if !found { try? FileManager.default.removeItem(at: Store.soundURL(file)) }
    }

    /// Labs tagging: when (Unix time) and where the race started.
    func setStartInfo(raceID: UUID, utc: Double, source: String, latitude: Double?, longitude: Double?,
                      accuracy: Double?, altitude: Double?) {
        update(raceID) { race in
            race.startUTC = utc
            race.clockSource = source
            race.latitude = latitude
            race.longitude = longitude
            race.locationAccuracy = accuracy
            race.altitude = altitude
        }
    }

    func setStartLine(raceID: UUID, latitude: Double, longitude: Double, accuracy: Double) {
        update(raceID) { race in
            race.startLineLatitude = latitude
            race.startLineLongitude = longitude
            race.startLineAccuracy = accuracy
        }
    }

    func setNames(raceID: UUID, names: [String]) {
        update(raceID) { $0.names = names }
    }

    func setVoiceNotes(raceID: UUID, title: String?, racers: [String], heard: String) {
        update(raceID) { race in
            race.title = title
            race.racers = racers.isEmpty ? nil : racers
            race.heardNotes = heard.isEmpty ? nil : heard
        }
    }

    func setLine(raceID: UUID, line: FinishLine) {
        update(raceID) { $0.line = line }
    }

    func deleteSplit(raceID: UUID, index: Int) {
        update(raceID) { race in
            guard race.splits.indices.contains(index) else { return }
            var finishes = race.namedFinishes
            finishes.remove(at: index)
            race.setFinishes(finishes, placeOf: nil)
        }
    }

    /// Puts a paddler's name on one finish (empty clears it). A name can only be on one finish.
    func setName(raceID: UUID, index: Int, name: String) {
        update(raceID) { race in
            guard race.splits.indices.contains(index) else { return }
            var finishes = race.namedFinishes
            if !name.isEmpty {
                for i in finishes.indices where finishes[i].name == name { finishes[i].name = "" }
            }
            finishes[index].name = name
            race.names = finishes.map(\.name)
        }
    }

    func attachSound(raceID: UUID, file: String, startedAt: Double) {
        update(raceID) { race in
            race.sound = file
            race.soundStart = current?.id == raceID ? startedAt - startTime : nil
        }
    }

    /// A stopped race that really ran (more than a few seconds) is always filed, even with no finishes and
    /// no video, so a race never silently disappears; only an accidental START-then-STOP is dropped.
    private func keeps(_ race: Race) -> Bool {
        race.isWorthKeeping || (phase == .stopped && stoppedElapsed >= 3)
    }

    /// Saved after every split, so a crash or a dead battery mid-race loses nothing.
    private func save() {
        var all = history
        if let race = current {
            let filed = all.firstIndex { $0.id == race.id }
            if keeps(race) {
                if filed == nil { all.insert(race, at: 0) }
            } else if let filed, phase == .stopped {
                // An accidental START-then-STOP still on screen: not worth writing down.
                all.remove(at: filed)
            }
        }
        Store.save(all)
        if phase == .running, let race = current,
           let data = try? JSONEncoder().encode(Live(race: race, start: startTime)) {
            UserDefaults.standard.set(data, forKey: Self.liveKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.liveKey)
        }
    }
}

extension Race {
    /// A race goes into history if it has a finish, a video to pick finishes from, or voice notes
    /// (a spoken title or names), so naming a race is never thrown away.
    var isWorthKeeping: Bool { !splits.isEmpty || video != nil || title != nil || !(racers ?? []).isEmpty }

    /// Race time of the start of the saved radio sound (works out older saves too).
    var soundStartRaceTime: Double? {
        goSoundStart ?? goSoundOffset.map { (startAdjust ?? 0) - $0 }
    }

    // MARK: Where the start is, relative to the radio sound

    /// The clock's start as a time in the saved radio clip.
    var startInSound: Double? { soundStartRaceTime.map { -$0 } }

    /// The hand tap as a time in the saved radio clip.
    var tapInSound: Double? {
        goTapClipTime ?? (goSoundOffset.flatMap { offset in goCorrection.map { offset + $0 } })
    }

    /// One plain sentence about where the start is, for races where a radio "go" was heard.
    var startDescription: String? {
        guard heardGo == true || goSound != nil else { return nil }
        if goEstimated == true {
            return "Radio GO heard, but its exact start wasn't clear. Check it with Hear & adjust start."
        }
        guard let start = startInSound, let go = goSoundOffset else {
            // The sound is still being saved.
            if let moved = goCorrection {
                return String(format: "Radio GO heard. Your START moved back %.2f s to the start of the word.", moved)
            }
            return "Radio GO heard. Clock started at the start of the word."
        }
        let tolerance = 0.006
        if abs(start - go) < tolerance {
            if let tap = tapInSound {
                return String(format: "Start is on the radio GO. Your tap was %.2f s later.", tap - go)
            }
            return "Start is on the radio GO."
        }
        if let tap = tapInSound, abs(start - tap) < tolerance {
            return String(format: "Start is on your tap, %.2f s after the radio GO.", tap - go)
        }
        return String(format: "Start set by hand, %+.2f s from the radio GO.", start - go)
    }

}

enum Store {
    private static let queue = DispatchQueue(label: "DockTimer.store")

    static var videoFolder: URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func videoURL(_ name: String) -> URL {
        videoFolder.appendingPathComponent(name)
    }

    static func soundURL(_ name: String) -> URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    /// Space taken by every race video.
    static func videoBytes() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: videoFolder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func deleteVideo(_ name: String) {
        try? FileManager.default.removeItem(at: videoURL(name))
    }

    private static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("races.json")
    }

    static func load() -> [Race] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Race].self, from: data)) ?? []
    }

    static func save(_ races: [Race]) {
        guard let data = try? JSONEncoder().encode(races) else { return }
        let target = url
        queue.async {
            try? data.write(to: target, options: .atomic)
        }
    }
}
