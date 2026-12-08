import Combine
import Foundation
import UIKit

// Launch report, the note outbox and the start-up glue for the launch guard.
//
// Reporting only. The only thing that ever leaves the phone from here is an inert Nightscout Note (text only,
// through the existing Note upload). No glucose, insulin or personal data is put in the text.

// MARK: - Report text (pure)

enum BaysylLaunchReport {
    /// Upper bound for one Note, in characters.
    static let noteLimit = 1500
    static let prefix = "Trio launch report:"

    static func text(
        priorUnfinished: Int,
        safeMode: Bool,
        build: String,
        stages: [BaysylBreadcrumb],
        addOns: BaysylAddOnState? = nil,
        limit: Int = noteLimit
    ) -> String {
        let lastStage = stages.last?.stage ?? "unknown"
        // The add-on line is the state when the report is written (this launch), not during the failed one.
        // It goes before the stages so a long stage list cannot cut it off.
        let addOnPart = addOns.map { "add-ons now: \($0.reportLine); " } ?? ""
        let text = "\(prefix) previous launch did not finish (\(max(0, priorUnfinished)) in a row); "
            + "last stage: \(lastStage); safe mode: \(safeMode ? "on" : "off"); build \(build); "
            + addOnPart
            + "stages: \(compactStages(stages))"
        return truncate(text, limit: limit)
    }

    /// "app init+0s > services assembled+2s": each stage with whole seconds since the first one.
    static func compactStages(_ stages: [BaysylBreadcrumb]) -> String {
        guard let first = stages.first else { return "none" }
        return stages.map { crumb in
            let offset = max(0, crumb.time - first.time)
            return "\(crumb.stage)+\(BaysylBreadcrumb.wholeSeconds(offset))s"
        }.joined(separator: " > ")
    }

    /// "<branch and sha>/<build number>", with "unknown" for a missing part.
    static func buildLabel(branchAndSha: String?, buildNumber: String?) -> String {
        let branch = (branchAndSha ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let number = (buildNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(branch.isEmpty ? "unknown" : branch)/\(number.isEmpty ? "unknown" : number)"
    }

    /// Never longer than `limit` characters; a cut text ends in "...".
    static func truncate(_ text: String, limit: Int) -> String {
        let ending = "..."
        guard limit > ending.count else { return String(text.prefix(max(0, limit))) }
        guard text.count > limit else { return text }
        return String(text.prefix(limit - ending.count)) + ending
    }

    static var currentBuildLabel: String {
        buildLabel(branchAndSha: BuildDetails.shared.branchAndSha, buildNumber: Bundle.main.buildVersionNumber)
    }
}

// MARK: - Outbox

/// Notes waiting to be uploaded, kept in UserDefaults so they survive until Nightscout can be reached.
final class BaysylNoteOutbox {
    struct Entry: Equatable {
        let createdAt: Date
        let note: String

        var encoded: String {
            BaysylBreadcrumb.wholeSeconds(createdAt.timeIntervalSince1970) + "|" + note
        }

        init(createdAt: Date, note: String) {
            self.createdAt = createdAt
            self.note = note
        }

        init?(encoded: String) {
            guard let separator = encoded.firstIndex(of: "|"),
                  let time = Double(encoded[..<separator]), time.isFinite else { return nil }
            let note = String(encoded[encoded.index(after: separator)...])
            guard !note.isEmpty else { return nil }
            self.init(createdAt: Date(timeIntervalSince1970: time), note: note)
        }
    }

    static let key = "bryan.diagnostics.noteOutbox"
    /// Oldest entries are dropped beyond this. Notes the user made by hand (see `keptPrefixes`) are counted
    /// apart, so a run of diagnostic Notes can never push one of them out.
    static let limit = 12
    /// Notes that record something the user did. They are only ever dropped for their own, larger limit.
    static let keptPrefixes = ["Coffee:", "Settings:"]
    static let keptLimit = 40

    static func isKept(_ note: String) -> Bool {
        keptPrefixes.contains { note.hasPrefix($0) }
    }

    /// What stays in the outbox, in the order given (oldest first): the newest `keptLimit` of the user's own
    /// notes and the newest `limit` of everything else.
    static func trimmed(_ entries: [Entry]) -> [Entry] {
        var keptRoom = keptLimit
        var otherRoom = limit
        var keep = [Bool](repeating: false, count: entries.count)
        for index in entries.indices.reversed() {
            if isKept(entries[index].note) {
                if keptRoom > 0 {
                    keptRoom -= 1
                    keep[index] = true
                }
            } else if otherRoom > 0 {
                otherRoom -= 1
                keep[index] = true
            }
        }
        return entries.indices.filter { keep[$0] }.map { entries[$0] }
    }

    /// How many notes are waiting in `defaults` and the time of the oldest. Read-only, for the settings
    /// snapshot: one UserDefaults read, no lock.
    static func waiting(in defaults: UserDefaults) -> (count: Int, oldest: Date?) {
        let all = (defaults.stringArray(forKey: key) ?? []).compactMap(Entry.init(encoded:))
        return (all.count, all.map(\.createdAt).min())
    }

    static let shared = BaysylNoteOutbox(defaults: .standard)

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var isFlushing = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var entries: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return readLocked()
    }

    func enqueue(_ note: String, at date: Date = Date()) {
        let text = BaysylLaunchReport.truncate(
            note.replacingOccurrences(of: "\n", with: " "),
            limit: BaysylLaunchReport.noteLimit
        )
        guard !text.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var all = readLocked()
        all.append(Entry(createdAt: date, note: text))
        writeLocked(Self.trimmed(all))
    }

    func remove(_ sent: [Entry]) {
        lock.lock()
        defer { lock.unlock() }
        let sentKeys = Set(sent.map(\.encoded))
        writeLocked(readLocked().filter { !sentKeys.contains($0.encoded) })
    }

    /// Uploads what is waiting. Entries are removed only when `upload` reports success.
    /// `upload` receives each note with a distinct time (Nightscout merges same-time treatments of one type).
    @discardableResult func flush(upload: ([(note: String, createdAt: Date)]) async -> Bool) async -> Bool {
        guard beginFlush() else { return false }
        defer { endFlush() }
        // A note queued while an upload was in the air would otherwise wait for the next trigger: look again
        // after each pass (a few passes at most, so this can never spin).
        for _ in 0 ..< Self.flushPasses {
            let waiting = entries
            guard !waiting.isEmpty else { return true }
            guard await upload(Self.distinctTimes(waiting)) else { return false }
            remove(waiting)
        }
        return entries.isEmpty
    }

    static let flushPasses = 3
    /// The least distance between the times of two notes in one upload.
    static let timeStep: TimeInterval = 0.002

    static func distinctTimes(_ entries: [Entry]) -> [(note: String, createdAt: Date)] {
        var result: [(note: String, createdAt: Date)] = []
        for entry in entries.sorted(by: { $0.createdAt < $1.createdAt }) {
            var date = entry.createdAt
            // Two milliseconds, not one: the upload writes whole milliseconds, and a one-millisecond step on a
            // whole second can come out as the same text after rounding down.
            if let previous = result.last?.createdAt, date < previous.addingTimeInterval(Self.timeStep) {
                date = previous.addingTimeInterval(Self.timeStep)
            }
            result.append((note: entry.note, createdAt: date))
        }
        return result
    }

    private func beginFlush() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFlushing else { return false }
        isFlushing = true
        return true
    }

    private func endFlush() {
        lock.lock()
        defer { lock.unlock() }
        isFlushing = false
    }

    private func readLocked() -> [Entry] {
        (defaults.stringArray(forKey: Self.key) ?? []).compactMap(Entry.init(encoded:))
    }

    private func writeLocked(_ entries: [Entry]) {
        defaults.set(entries.map(\.encoded), forKey: Self.key)
    }
}

// MARK: - Retry on each glucose reading

/// When a waiting note is tried again: at most once per `interval`, and only when something is waiting.
struct BaysylOutboxRetry: Equatable {
    static let interval: TimeInterval = 5 * 60

    var lastAttempt: Date?

    /// True when a flush should be started now; the attempt is then remembered. A last attempt in the future
    /// (the clock was set back) does not block.
    mutating func shouldFlush(waiting: Int, now: Date) -> Bool {
        guard waiting > 0 else { return false }
        if let lastAttempt {
            let elapsed = now.timeIntervalSince(lastAttempt)
            if elapsed >= 0, elapsed < Self.interval { return false }
        }
        lastAttempt = now
        return true
    }
}

/// Tries the outbox again after a glucose reading (which is what wakes Trio in the background), so a Note
/// whose first upload failed does not wait for the next tap or launch. Everything happens on its own utility
/// queue; while the outbox is empty a reading costs one small UserDefaults read. Reporting only: it calls
/// the same guarded `BaysylStartup.flushOutbox()` as every other trigger.
final class BaysylOutboxPump: @unchecked Sendable {
    static let shared = BaysylOutboxPump()

    private let queue = DispatchQueue(label: "bryan.baysyl.outboxPump", qos: .utility)
    private var started = false
    private var subscription: AnyCancellable?
    private var retry = BaysylOutboxRetry()

    /// Subscribes once, after the launch has finished and the services exist, and never in safe mode.
    /// Called when the launch finishes. Returns at once.
    func startIfNeeded() {
        let launchGuard = BaysylLaunchGuard.shared
        guard !BaysylLaunchGuard.isRunningTests, !launchGuard.isSafeMode,
              launchGuard.isFinished, launchGuard.areServicesReady else { return }
        // The lookup is made on the main thread (see `BaysylStartup.uploadServices`); the rest on `queue`.
        DispatchQueue.main.async { [weak self] in
            guard let self, let glucoseStorage = TrioApp.resolver.resolve(GlucoseStorage.self) else { return }
            self.queue.async { [weak self] in
                guard let self, !self.started else { return }
                self.started = true
                self.subscription = glucoseStorage.updatePublisher
                    .receive(on: self.queue)
                    .sink { [weak self] _ in self?.glucoseUpdated() }
            }
        }
    }

    // On `queue`.
    private func glucoseUpdated() {
        let waiting = BaysylNoteOutbox.waiting(in: .standard).count
        guard retry.shouldFlush(waiting: waiting, now: Date()) else { return }
        BaysylStartup.flushOutbox()
    }
}

/// Keeps the app running for the few seconds an upload takes when the phone is locked straight after a tap.
/// Main actor only; ended when the upload returns or when iOS says the time is up, whichever is first.
@MainActor final class BaysylBackgroundHold {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    static func begin(name: String) -> BaysylBackgroundHold {
        let hold = BaysylBackgroundHold()
        hold.identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
            // Called on the main thread by iOS when the time runs out.
            MainActor.assumeIsolated { hold.end() }
        }
        return hold
    }

    func end() {
        guard identifier != .invalid else { return }
        let ending = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(ending)
    }
}

// MARK: - Start-up glue

/// The few calls the app makes into the launch guard. Each one is cheap and cannot throw.
enum BaysylStartup {
    /// Earliest point of app start. Safe to call again (the app delegate does, to cover a prewarmed process).
    static func appInit() {
        // A prewarmed process has not been asked to launch yet; the app delegate starts the guard when it is.
        guard !BaysylLaunchGuard.isPrewarming else { return }
        startOnce()
    }

    /// The app delegate's `didFinishLaunching`: a real launch, prewarmed or not.
    static func didFinishLaunching() {
        startOnce()
    }

    private static func startOnce() {
        guard beginOnce() else { return }
        let launchGuard = BaysylLaunchGuard.shared
        let info = launchGuard.start()
        launchGuard.scheduleFinish { finishedInfo in
            launchFinished(finishedInfo)
        }
        guard !BaysylLaunchGuard.isRunningTests else { return }
        BaysylMainThreadHeartbeat.shared.start()
        // After several failed starts in a row even the diagnostics subscriber stays out of the way.
        if info.priorUnfinished < BaysylLaunchGuardCore.diagnosticsCutoff {
            BaysylDiagnosticsSubscriber.shared.register()
        }
    }

    static func servicesAssembled() {
        BaysylLaunchGuard.shared.mark(.servicesAssembled)
        flushOutbox()
    }

    static func sceneActive() {
        BaysylLaunchGuard.shared.mark(.sceneActive)
        flushOutbox()
    }

    /// Queues the one launch report when the previous launch did not finish, then tries to upload.
    static func launchFinished(_ info: BaysylLaunchInfo) {
        if info.previousLaunchDidNotFinish {
            BaysylNoteOutbox.shared.enqueue(
                BaysylLaunchReport.text(
                    priorUnfinished: info.priorUnfinished,
                    safeMode: info.safeMode,
                    build: BaysylLaunchReport.currentBuildLabel,
                    stages: info.previousStages,
                    addOns: BaysylAddOnState.current
                )
            )
        }
        flushOutbox()
        // Build 13 add-ons, both off by default and off in safe mode. Each call returns at once and does
        // nothing while its switch is off. Started here so neither can run during launch.
        BaysylSpeechService.shared.startIfNeeded()
        // A cold launch gets no "became active" Health tick (the scene is active before the services exist),
        // so the first one is made here. Same rules as every tick: switch on, app active, unlocked, throttled.
        HealthShareService.appDidBecomeActive()
        // Display only: workouts for the Home chart, read from Health in its own task. Off in safe mode.
        WorkoutMarkerService.poke()
        BaysylBriefService.launchFinished()
        // "Tell me when Baysyl goes quiet": listens for glucose updates only while its switch is on.
        BaysylQuietService.shared.startIfNeeded()
        // Reporting only: waiting Notes are tried again after a glucose reading. Not in safe mode.
        BaysylOutboxPump.shared.startIfNeeded()
    }

    /// Uploads waiting notes in its own low-priority task. Does nothing until this launch has finished and the
    /// services exist (resolving them earlier would build the service graph before Core Data is ready).
    static func flushOutbox() {
        let launchGuard = BaysylLaunchGuard.shared
        guard !BaysylLaunchGuard.isRunningTests, launchGuard.isFinished, launchGuard.areServicesReady else { return }
        Task.detached(priority: .utility) {
            // Nothing waiting: no upload, and no reason to hold the app awake.
            let waiting = BaysylNoteOutbox.waiting(in: .standard)
            guard waiting.count >= 1 else { return }
            let hold = await BaysylBackgroundHold.begin(name: "bryan.baysyl.outbox")
            await BaysylNoteOutbox.shared.flush { notes in
                guard let services = await uploadServices(), services.settings.settings.isUploadEnabled
                else { return false }
                return await services.nightscout.uploadDatedNoteTreatments(notes)
            }
            await hold.end()
        }
    }

    /// The two services an upload needs, looked up once and on the main thread. The Home screen resolves
    /// services from its view body on the main thread through the container itself; a lookup from a background
    /// task at the same moment is a data race inside the container (seen under the thread sanitizer). Now that
    /// the outbox is tried after glucose readings too, the lookup is kept to the main thread and done once.
    @MainActor private static var cachedUploadServices: (settings: SettingsManager, nightscout: NightscoutManager)?

    @MainActor private static func uploadServices() -> (settings: SettingsManager, nightscout: NightscoutManager)? {
        if let cachedUploadServices { return cachedUploadServices }
        guard let settings = TrioApp.resolver.resolve(SettingsManager.self),
              let nightscout = TrioApp.resolver.resolve(NightscoutManager.self) else { return nil }
        cachedUploadServices = (settings, nightscout)
        return cachedUploadServices
    }

    private static let startLock = NSLock()
    private static var started = false

    private static func beginOnce() -> Bool {
        startLock.lock()
        defer { startLock.unlock() }
        guard !started else { return false }
        started = true
        return true
    }
}
