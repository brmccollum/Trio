import Foundation

// The settings history (every saved basal, ISF and carb ratio schedule, 50 of each) and the record of every
// load, save and restore.
//
// Records only. This file never stores a therapy setting: it is told about a save AFTER the stock editor has
// stored it (`didSave`, called from the stock save paths), and it is told about a load after the editor's
// in-memory fields were filled (`noteLoaded`). Its own file (`Application Support/Baysyl/settings-history.json`)
// holds copies for the History list; nothing reads that file back into a setting except through the editor,
// on screen, followed by the user's own Save press.
//
// Threading: the file is read and written only on `queue` (a serial utility queue). The main thread never waits
// for it. `pending` (what was last loaded into each editor) sits behind `pendingLock`, a leaf lock held only to
// read or replace one dictionary entry: no I/O and no UserDefaults call happens while it is held.
// Nothing called from an editor (`saveStarted`, `didSave`, `noteLoaded`) writes a log line or touches a file on
// the caller's thread: Trio's `debug` runs its sink synchronously under a global lock, so every log line of
// this file is produced on `queue`. On the caller's thread there is only the leaf lock, the switch, and (after
// a Save that used a suggestion) a few small UserDefaults values.

// MARK: - Model (pure)

struct BaysylSettingsVersion: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// Saved after typing in the editor.
        case typed
        /// Saved after loading a Baysyl suggestion (`sourceID` is its id).
        case suggestion
        /// Saved after loading a version from History (`restoredFrom` is that version's time).
        case restore
        /// The schedule as it was before the first save this history saw.
        case before
    }

    var id: UUID
    var savedAt: Date
    var kind: TherapyKind
    var steps: [TherapyStep]
    var source: Source
    var sourceID: String?
    var restoredFrom: Date?
    /// The loaded values were changed in the editor before Save.
    var edited: Bool = false
}

/// One line of the record: a load into an editor, a save, or a restore load.
struct BaysylSettingsEvent: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable {
        case loadSuggestion = "load suggestion"
        case loadRestore = "load restore"
        case save
    }

    var at: Date
    var action: Action
    var kind: TherapyKind
    /// "typed", "suggestion <id>", "restore <time>", with ", edited" when the loaded values were changed.
    var source: String
    var old: [TherapyStep]
    var new: [TherapyStep]
}

struct BaysylSettingsLedgerFile: Codable, Equatable, Sendable {
    var v: Int = 1
    var versions: [BaysylSettingsVersion] = []
    var events: [BaysylSettingsEvent] = []
}

/// What was last loaded into an editor, so the next Save can say where its values came from.
struct BaysylPendingLoad: Equatable, Sendable {
    var kind: TherapyKind
    var steps: [TherapyStep]
    var source: BaysylSettingsVersion.Source
    var sourceID: String?
    var restoredFrom: Date?
    /// Tells this load from any other, so a Save only ever uses up the load it was pressed with.
    var token = UUID()
}

/// Taken at the moment the stock Save is pressed (`saveStarted`) and handed back when the stock code has
/// stored the schedule (`didSave`). It fixes, at the press, which loaded suggestion or restore this Save
/// carries and what was stored before it; whatever is loaded or closed while a basal Save waits for the pump
/// cannot change it. A Save that fails simply never hands its ticket back.
struct BaysylSaveTicket: Sendable {
    let kind: TherapyKind
    /// The schedule exactly as stored before this Save; nil when that could not be read.
    let old: [TherapyStep]?
    let load: BaysylPendingLoad?
}

enum BaysylSettingsHistory {
    static let perKindLimit = 50
    static let eventLimit = 100
    /// A file larger than this is not read (it is replaced by the next save). 150 versions of 48 steps are
    /// well under 1 MB.
    static let maxFileBytes = 2_000_000

    static let schemaVersion = 1

    /// The file's content, or an empty history when there is none or it cannot be used.
    static func decode(_ data: Data?) -> BaysylSettingsLedgerFile {
        guard let data else { return BaysylSettingsLedgerFile() }
        return decodeChecked(data) ?? BaysylSettingsLedgerFile()
    }

    /// nil = unreadable (too large, not this JSON, another schema version): the store then moves the file
    /// aside instead of writing over it.
    static func decodeChecked(_ data: Data) -> BaysylSettingsLedgerFile? {
        guard data.count <= maxFileBytes,
              let file = try? JSONDecoder().decode(BaysylSettingsLedgerFile.self, from: data),
              file.v == schemaVersion
        else { return nil }
        // Whatever the file says, the bounds hold after reading it.
        return BaysylSettingsLedgerFile(v: file.v, versions: trimmed(file.versions), events: trimmedEvents(file.events))
    }

    /// Newest first, at most `eventLimit`, events with an impossible step count dropped.
    static func trimmedEvents(_ events: [BaysylSettingsEvent]) -> [BaysylSettingsEvent] {
        let usable = events.filter { event in
            event.old.count <= TherapySchedule.maxSteps && event.new.count <= TherapySchedule.maxSteps
        }
        return Array(usable.sorted { $0.at > $1.at }.prefix(eventLimit))
    }

    /// Newest first, at most `perKindLimit` of each kind. A version is dropped when its schedule is not one a
    /// stock editor could have saved (`TherapySchedule.isWellFormed`: step count, times, order, numbers), or
    /// when its id repeats. So nothing the History list shows or sums can hold a corrupt time or value.
    static func trimmed(_ versions: [BaysylSettingsVersion]) -> [BaysylSettingsVersion] {
        var room: [TherapyKind: Int] = [:]
        var seen = Set<UUID>()
        var result: [BaysylSettingsVersion] = []
        for version in versions.sorted(by: { $0.savedAt > $1.savedAt }) {
            guard TherapySchedule.isWellFormed(version.steps) else { continue }
            guard seen.insert(version.id).inserted else { continue }
            let used = room[version.kind, default: 0]
            guard used < perKindLimit else { continue }
            room[version.kind] = used + 1
            result.append(version)
        }
        return result
    }

    /// Where the saved values came from, given what was last loaded into that editor.
    static func source(kind: TherapyKind, new: [TherapyStep], pending: BaysylPendingLoad?)
        -> (source: BaysylSettingsVersion.Source, id: String?, restoredFrom: Date?, edited: Bool)
    {
        guard let pending, pending.kind == kind else { return (.typed, nil, nil, false) }
        return (pending.source, pending.sourceID, pending.restoredFrom, pending.steps != new)
    }

    /// The file after a save: the new version (and, when this kind has no version yet, the schedule as it
    /// was before, so the very first save can be undone too), plus the event.
    static func recordingSave(
        _ file: BaysylSettingsLedgerFile,
        version: BaysylSettingsVersion,
        old: [TherapyStep],
        event: BaysylSettingsEvent
    ) -> BaysylSettingsLedgerFile {
        var copy = file
        let firstOfKind: Bool = !copy.versions.contains(where: { $0.kind == version.kind })
        if firstOfKind, TherapySchedule.isWellFormed(old), !TherapySchedule.same(old, version.steps) {
            copy.versions.append(BaysylSettingsVersion(
                id: UUID(),
                savedAt: version.savedAt.addingTimeInterval(-0.001),
                kind: version.kind,
                steps: old,
                source: .before
            ))
        }
        copy.versions.append(version)
        copy.versions = trimmed(copy.versions)
        return recordingEvent(copy, event)
    }

    static func recordingEvent(_ file: BaysylSettingsLedgerFile, _ event: BaysylSettingsEvent) -> BaysylSettingsLedgerFile {
        var copy = file
        copy.events.insert(event, at: 0)
        copy.events = trimmedEvents(copy.events)
        return copy
    }

    /// Count and newest time per kind (keys "basal", "isf", "cr"), for the settings snapshot.
    static func summary(_ file: BaysylSettingsLedgerFile) -> (counts: [String: Int], newest: [String: Date]) {
        var counts: [String: Int] = [:]
        var newest: [String: Date] = [:]
        for version in file.versions {
            counts[version.kind.rawValue, default: 0] += 1
            if newest[version.kind.rawValue].map({ version.savedAt > $0 }) ?? true {
                newest[version.kind.rawValue] = version.savedAt
            }
        }
        return (counts, newest)
    }

    /// "suggestion basal-1202a", "restore 2026-11-30T21:14:00Z, edited", "typed".
    static func sourceText(
        _ source: BaysylSettingsVersion.Source,
        id: String?,
        restoredFrom: Date?,
        edited: Bool
    ) -> String {
        var text: String
        switch source {
        case .typed: text = "typed"
        case .before: text = "before"
        case .suggestion: text = "suggestion \(id ?? "?")"
        case .restore:
            text = "restore " + (restoredFrom.map { ISO8601DateFormatter().string(from: $0) } ?? "?")
        }
        if edited { text += ", edited" }
        return text
    }

    /// The inert Nightscout Note for a save that came from a suggestion or a restore; nil for a typed save.
    static func noteText(
        kind: TherapyKind,
        source: BaysylSettingsVersion.Source,
        id: String?,
        restoredFrom: Date?,
        edited: Bool,
        timeZone: TimeZone = .current
    ) -> String? {
        let tail = edited ? ", edited before Save" : ""
        switch source {
        case .suggestion:
            return "Settings: \(kind.noteName) from Baysyl suggestion \(id ?? "unknown")\(tail)"
        case .restore:
            let when = restoredFrom.map { noteDate($0, timeZone: timeZone) } ?? "an earlier version"
            return "Settings: \(kind.noteName) restored from \(when)\(tail)"
        case .before,
             .typed:
            return nil
        }
    }

    /// "Nov 30 2026 9:14 pm" in the phone's time zone.
    static func noteDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MMM d yyyy h:mm a"
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter.string(from: date)
    }

    /// One line for the History list: "6 steps, 0.50 to 0.85 U/h, 14.65 U/day".
    static func summaryLine(_ version: BaysylSettingsVersion, units: GlucoseUnits) -> String {
        let values = version.steps.map(\.value)
        guard let low = values.min(), let high = values.max() else { return "empty" }
        let kind = version.kind
        var text = version.steps.count == 1 ? "1 step, " : "\(version.steps.count) steps, "
        if low == high {
            text += TherapyFormat.withUnit(low, kind: kind, units: units)
        } else {
            text += TherapyFormat.value(low, kind: kind, units: units) + " to "
                + TherapyFormat.withUnit(high, kind: kind, units: units)
        }
        if kind == .basal {
            text += ", " + TherapyFormat
                .number(TherapySchedule.dailyTotal(version.steps), minimumFractionDigits: 2, maximumFractionDigits: 2)
                + " U/day"
        }
        return text
    }
}

// MARK: - Applied suggestions (replay protection)

/// Every suggestion a Save used (the last 50), in UserDefaults. One id is never loadable twice, whatever kind
/// it was applied under and whatever was saved since. Fifty cannot be reached inside a suggestion's 7-day life
/// while the waiting rule (`BaysylSettingsSuggestionCheck.sameKindWait`) holds.
enum BaysylAppliedLog {
    static let key = "bryan.settingsSuggestions.applied"
    static let limit = 50
    static let maxBytes = 100_000

    /// nil = the stored record is there but unreadable (which rejects every suggestion).
    static func decode(_ data: Data) -> [BaysylAppliedSuggestion]? {
        guard data.count <= maxBytes,
              let list = try? JSONDecoder().decode([BaysylAppliedSuggestion].self, from: data)
        else { return nil }
        return Array(list.suffix(limit))
    }

    static func adding(_ entry: BaysylAppliedSuggestion, to list: [BaysylAppliedSuggestion]) -> [BaysylAppliedSuggestion] {
        var copy = list.filter { $0.id != entry.id }
        copy.append(entry)
        return Array(copy.suffix(limit))
    }

    /// Empty when nothing was ever applied; nil when the stored record cannot be read.
    static func read(_ defaults: UserDefaults) -> [BaysylAppliedSuggestion]? {
        guard let object = defaults.object(forKey: key) else { return [] }
        guard let data = object as? Data else { return nil }
        return decode(data)
    }

    /// Adds one entry. An unreadable record is left as it is (suggestions stay refused), never papered over.
    static func record(_ entry: BaysylAppliedSuggestion, in defaults: UserDefaults) {
        guard let existing = read(defaults) else { return }
        guard let data = try? JSONEncoder().encode(adding(entry, to: existing)) else { return }
        defaults.set(data, forKey: key)
    }
}

// MARK: - Store

final class BaysylSettingsLedger: @unchecked Sendable {
    static let countsKey = "bryan.settingsHistory.counts"
    static let newestKey = "bryan.settingsHistory.newest"
    static let lastAppliedIDKey = "bryan.settingsSuggestions.lastAppliedId"
    static let lastAppliedAtKey = "bryan.settingsSuggestions.lastAppliedAt"
    /// The time of the last history write that failed; removed by the next one that succeeds.
    static let writeFailedAtKey = "bryan.settingsHistory.writeFailedAt"

    static let shared = BaysylSettingsLedger(
        fileURL: BaysylSettingsLedger.defaultFileURL,
        defaults: .standard,
        isEnabled: { BaysylAddOns.settingsSuggestions },
        sendNote: { note in
            BaysylNoteOutbox.shared.enqueue(note)
            BaysylStartup.flushOutbox()
        }
    )

    static var defaultFileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Baysyl", isDirectory: true)
            .appendingPathComponent("settings-history.json")
    }

    private let fileURL: URL?
    private let defaults: UserDefaults
    private let isEnabled: () -> Bool
    private let sendNote: (String) -> Void
    private let queue = DispatchQueue(label: "bryan.baysyl.settingsHistory", qos: .utility)
    private let pendingLock = NSLock()
    private var pending: [TherapyKind: BaysylPendingLoad] = [:]

    init(
        fileURL: URL?,
        defaults: UserDefaults,
        isEnabled: @escaping () -> Bool,
        sendNote: @escaping (String) -> Void
    ) {
        self.fileURL = fileURL
        self.defaults = defaults
        self.isEnabled = isEnabled
        self.sendNote = sendNote
    }

    // MARK: Called by the tools view

    /// A new editor of this kind is on screen: whatever was loaded into an earlier one is gone with it, so a
    /// Save in this editor is typed unless something is loaded again. (Not called when the same editor comes
    /// back into view, e.g. after a look at another tab: its loaded values are still in it.)
    func editorOpened(_ kind: TherapyKind) {
        pendingLock.lock()
        pending[kind] = nil
        pendingLock.unlock()
    }

    /// Called right BEFORE the editor's in-memory fields are filled from a suggestion or a version. Records
    /// the event and remembers the source for the next Save. Stores no setting. Returns false, and does
    /// nothing at all, while the switch is off or the app is in safe mode: the caller then must not load.
    @discardableResult func noteLoaded(_ load: BaysylPendingLoad, editorBefore: [TherapyStep], at date: Date = Date()) -> Bool {
        guard isEnabled() else { return false }
        pendingLock.lock()
        pending[load.kind] = load
        pendingLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            let action: BaysylSettingsEvent.Action = load.source == .restore ? .loadRestore : .loadSuggestion
            let source = BaysylSettingsHistory.sourceText(
                load.source,
                id: load.sourceID,
                restoredFrom: load.restoredFrom,
                edited: false
            )
            let event = BaysylSettingsEvent(
                at: date,
                action: action,
                kind: load.kind,
                source: source,
                old: editorBefore,
                new: load.steps
            )
            let before = Self.describe(editorBefore)
            let after = Self.describe(load.steps)
            debug(
                .service,
                "Baysyl settings: \(action.rawValue) \(load.kind.rawValue) from \(source); \(before) -> \(after) (not saved)"
            )
            guard let file = self.read() else { return }
            self.write(BaysylSettingsHistory.recordingEvent(file, event))
        }
        return true
    }

    /// The editor did not take a load exactly and was put back: that load is no longer the source of a Save.
    func loadWithdrawn(_ load: BaysylPendingLoad) {
        pendingLock.lock()
        if pending[load.kind]?.token == load.token { pending[load.kind] = nil }
        pendingLock.unlock()
        queue.async {
            debug(.service, "Baysyl settings: load into the \(load.kind.rawValue) editor withdrawn (editor put back)")
        }
    }

    // MARK: Called by the stock editors' save()

    /// Called by a stock editor when its Save is pressed, before the stock code stores anything. Only notes
    /// which load (if any) this Save carries and what was stored before. One leaf lock; no I/O, no log, no
    /// defaults; cannot fail.
    func saveStarted(kind: TherapyKind, old: [TherapyStep]?) -> BaysylSaveTicket {
        pendingLock.lock()
        let load = pending[kind]
        pendingLock.unlock()
        return BaysylSaveTicket(kind: kind, old: old, load: load)
    }

    /// Called by the stock editors right AFTER their Save stored the schedule (for basal: after the pump accepted
    /// it), with the ticket taken at the press. Keeps a version, records the event, marks a used suggestion as
    /// applied and, for a save that came from a suggestion or a restore, queues an inert Note. Stores no
    /// setting. Nothing at all while the switch is off or the app is in safe mode. The file, the Note and the
    /// log line are all produced on `queue`; the caller is never made to wait for any of them.
    func didSave(_ ticket: BaysylSaveTicket, new: [TherapyStep], at date: Date = Date()) {
        let kind = ticket.kind
        pendingLock.lock()
        if let used = ticket.load, pending[kind]?.token == used.token { pending[kind] = nil }
        pendingLock.unlock()
        guard isEnabled() else { return }

        let origin = BaysylSettingsHistory.source(kind: kind, new: new, pending: ticket.load)
        if origin.source == .suggestion, let id = origin.id {
            // Written before the stock save path starts its profile upload, so the snapshot in that upload
            // already carries it, and before anything else can ask whether this id was used. A few small
            // values, no lock held.
            BaysylAppliedLog.record(BaysylAppliedSuggestion(id: id, kind: kind, at: date), in: defaults)
            defaults.set(id, forKey: Self.lastAppliedIDKey)
            defaults.set(date, forKey: Self.lastAppliedAtKey)
        }
        let old: [TherapyStep] = ticket.old ?? []
        let oldKnown: Bool = ticket.old != nil

        queue.async { [weak self] in
            guard let self else { return }
            let sourceText = BaysylSettingsHistory.sourceText(
                origin.source,
                id: origin.id,
                restoredFrom: origin.restoredFrom,
                edited: origin.edited
            )
            let before = oldKnown ? Self.describe(old) : "unknown"
            debug(.service, "Baysyl settings: saved \(kind.rawValue) (\(sourceText)); \(before) -> \(Self.describe(new))")
            let note = BaysylSettingsHistory.noteText(
                kind: kind,
                source: origin.source,
                id: origin.id,
                restoredFrom: origin.restoredFrom,
                edited: origin.edited
            )
            if let note { self.sendNote(note) }
            let version = BaysylSettingsVersion(
                id: UUID(),
                savedAt: date,
                kind: kind,
                steps: new,
                source: origin.source,
                sourceID: origin.id,
                restoredFrom: origin.restoredFrom,
                edited: origin.edited
            )
            let event = BaysylSettingsEvent(at: date, action: .save, kind: kind, source: sourceText, old: old, new: new)
            guard let file = self.read() else { return }
            self.write(BaysylSettingsHistory.recordingSave(file, version: version, old: old, event: event))
        }
    }

    /// The versions of one kind, newest first, and the time of the last failed history write (nil when the last
    /// write worked). Read on `queue`, delivered on the main queue.
    func versions(_ kind: TherapyKind, completion: @escaping ([BaysylSettingsVersion], Date?) -> Void) {
        queue.async { [weak self] in
            let file = self?.read()
            let list = file?.versions.filter { $0.kind == kind } ?? []
            var failedAt = self?.defaults.object(forKey: Self.writeFailedAtKey) as? Date
            if file == nil, failedAt == nil { failedAt = Date() }
            DispatchQueue.main.async { completion(list, failedAt) }
        }
    }

    /// For tests: waits for the queue, then returns the file (empty when it cannot be read). Never called by
    /// the app.
    func fileForTesting() -> BaysylSettingsLedgerFile {
        queue.sync { read() ?? BaysylSettingsLedgerFile() }
    }

    // MARK: File (only on `queue`)

    /// The history file. Empty when there is none yet. A file that is there but not usable (not this JSON,
    /// another schema version, too large) is moved aside to `settings-history.unreadable.json`, not written
    /// over, and the history starts empty. nil when the file is there but could not be read at all (an I/O
    /// error): then nothing is written either, so a readable history is never replaced by an empty one.
    private func read() -> BaysylSettingsLedgerFile? {
        guard let fileURL else { return BaysylSettingsLedgerFile() }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return BaysylSettingsLedgerFile() }
        let size: Int? = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
        if let size, size > BaysylSettingsHistory.maxFileBytes {
            setAside(fileURL, why: "too large")
            return BaysylSettingsLedgerFile()
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            defaults.set(Date(), forKey: Self.writeFailedAtKey)
            debug(.service, "Baysyl settings: history file could not be read; nothing recorded this time")
            return nil
        }
        if let file = BaysylSettingsHistory.decodeChecked(data) { return file }
        setAside(fileURL, why: "not readable as a settings history")
        return BaysylSettingsLedgerFile()
    }

    private func setAside(_ fileURL: URL, why: String) {
        let aside = fileURL.deletingLastPathComponent().appendingPathComponent("settings-history.unreadable.json")
        try? FileManager.default.removeItem(at: aside)
        do {
            try FileManager.default.moveItem(at: fileURL, to: aside)
            debug(.service, "Baysyl settings: history file \(why); moved aside, history starts empty")
        } catch {
            debug(.service, "Baysyl settings: history file \(why) and could not be moved aside: \(error)")
        }
    }

    /// Writes the file, and only after that succeeded publishes the counts for the snapshot. A failure leaves
    /// the published counts as they were (they describe the file that is really on disk), sets
    /// `writeFailedAtKey` and is logged. The therapy Save that led here is never affected.
    @discardableResult private func write(_ file: BaysylSettingsLedgerFile) -> Bool {
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(file)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            defaults.set(Date(), forKey: Self.writeFailedAtKey)
            debug(.service, "Baysyl settings: history file not written: \(error)")
            return false
        }
        let summary = BaysylSettingsHistory.summary(file)
        defaults.set(summary.counts, forKey: Self.countsKey)
        defaults.set(summary.newest, forKey: Self.newestKey)
        defaults.removeObject(forKey: Self.writeFailedAtKey)
        return true
    }

    static func describe(_ steps: [TherapyStep]) -> String {
        steps.map { "\(TherapySchedule.clock($0.minutes)) \(describeValue($0.value))" }.joined(separator: ", ")
    }

    private static func describeValue(_ value: Decimal) -> String {
        TherapyFormat.number(value, minimumFractionDigits: 0, maximumFractionDigits: 4)
    }
}
