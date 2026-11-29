import Foundation

// Shared by the phone app, the watch app and the watch complication extension. Foundation only.
// Display only: nothing here is read by the algorithm, the pump, the CGM, Nightscout or any request the
// watch sends to the phone.

/// What the watch-face complication draws: the newest glucose reading, as the phone formatted it.
///
/// The watch app writes one of these to the watch's app-group defaults each time a NEW reading arrives
/// from the phone. The complication never treats it as current on its own: every drawing decision goes
/// through `WatchComplicationDisplay`, which compares `readingDate` with the time it is drawn for.
struct WatchComplicationSnapshot: Codable, Equatable {
    static let currentVersion = 1

    /// Format version. A snapshot with another version is ignored (the complication shows its icon).
    var version: Int = WatchComplicationSnapshot.currentVersion
    /// Glucose as shown to the user, already in their unit ("112" or "6.2").
    let glucose: String
    /// Trend as Trio names it ("Flat", "FortyFiveUp", ...), or nil when the source gave none.
    let trend: String?
    /// Change since the previous reading, signed, in the user's unit ("+2"). Empty when unknown.
    let delta: String
    /// "mg/dL" or "mmol/L".
    let units: String
    /// When the CGM took the reading. This, never the time of writing or sending, drives staleness.
    let readingDate: Date
    /// True while the optional Off-world theme is on in the app.
    let offworld: Bool

    /// Builds a snapshot from the pieces of a watch state. Nil when there is no usable reading:
    /// no glucose text, the "--" placeholder, or no reading time.
    static func make(
        glucose: String?,
        trend: String?,
        delta: String?,
        units: String?,
        readingDate: Date?,
        offworld: Bool
    ) -> WatchComplicationSnapshot? {
        guard let glucose = glucose?.trimmingCharacters(in: .whitespaces),
              !glucose.isEmpty, glucose != WatchComplicationDisplay.placeholder,
              let readingDate
        else { return nil }
        let cleanTrend = trend.flatMap { $0.isEmpty ? nil : $0 }
        let cleanDelta = delta.flatMap { $0 == WatchComplicationDisplay.placeholder ? nil : $0 } ?? ""
        return WatchComplicationSnapshot(
            glucose: glucose,
            trend: cleanTrend,
            delta: cleanDelta,
            units: units.flatMap { $0.isEmpty ? nil : $0 } ?? "mg/dL",
            readingDate: readingDate,
            offworld: offworld
        )
    }
}

// MARK: - Storage

enum WatchComplicationStore {
    /// WidgetKit kind of the complication; the watch app asks for reloads of this kind.
    static let widgetKind = "TrioWatchComplication"
    static let defaultsKey = "trio.watch.complicationSnapshot"
    /// Key of the small user-info transfer the phone uses to refresh the complication while the watch app
    /// is not on screen. Its value is an encoded `WatchComplicationSnapshot`.
    static let transferKey = "complicationSnapshot"
    /// Key in the watch-state payload: true while the phone's "Watch extras" add-on is on (and safe mode off).
    static let feedEnabledKey = "complicationFeed"

    /// App group suite name from the bundle's Info.plist (`AppGroupID`), nil when it is missing
    /// or was never expanded by the build.
    static func suiteName(bundle: Bundle = .main) -> String? {
        guard let name = bundle.object(forInfoDictionaryKey: "AppGroupID") as? String,
              !name.isEmpty, !name.contains("$(")
        else { return nil }
        return name
    }

    static func sharedDefaults(bundle: Bundle = .main) -> UserDefaults? {
        suiteName(bundle: bundle).flatMap { UserDefaults(suiteName: $0) }
    }

    static func encode(_ snapshot: WatchComplicationSnapshot) -> Data? {
        try? JSONEncoder().encode(snapshot)
    }

    /// Nil for missing, unreadable or other-version data. Never throws.
    static func decode(_ data: Data?) -> WatchComplicationSnapshot? {
        guard let data, let snapshot = try? JSONDecoder().decode(WatchComplicationSnapshot.self, from: data),
              snapshot.version == WatchComplicationSnapshot.currentVersion
        else { return nil }
        return snapshot
    }

    static func read(from defaults: UserDefaults?) -> WatchComplicationSnapshot? {
        decode(defaults?.data(forKey: defaultsKey))
    }

    /// The throttle: a snapshot is worth a write and a complication reload only when it carries a NEWER
    /// reading than the stored one, or the same reading with something visible changed (theme, text).
    /// An older reading never replaces a newer one.
    static func shouldPublish(_ snapshot: WatchComplicationSnapshot, over stored: WatchComplicationSnapshot?) -> Bool {
        guard let stored else { return true }
        // The same reading reaches the watch by two routes (watch state, complication transfer) whose
        // timestamps can differ by a rounding step; within a second it is the same reading.
        let gap = snapshot.readingDate.timeIntervalSince(stored.readingDate)
        if gap > sameReadingTolerance { return true }
        if gap < -sameReadingTolerance { return false }
        return snapshot.glucose != stored.glucose || snapshot.trend != stored.trend || snapshot.delta != stored.delta
            || snapshot.units != stored.units || snapshot.offworld != stored.offworld
    }

    static let sameReadingTolerance: TimeInterval = 1

    /// Writes `snapshot` when `shouldPublish` says so. Returns true when it wrote (the caller then asks
    /// WidgetKit for one reload).
    @discardableResult static func publish(_ snapshot: WatchComplicationSnapshot, to defaults: UserDefaults) -> Bool {
        guard shouldPublish(snapshot, over: read(from: defaults)), let data = encode(snapshot) else { return false }
        defaults.set(data, forKey: defaultsKey)
        return true
    }

    /// Removes the stored snapshot. Returns true when there was one (the caller then asks for one reload).
    @discardableResult static func clear(_ defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return false }
        defaults.removeObject(forKey: defaultsKey)
        return true
    }
}

// MARK: - What is drawn

/// The complication's safety rule in one place: an old number is never drawn as if it were current.
struct WatchComplicationDisplay: Equatable {
    static let placeholder = "--"
    /// A reading this old or older is not shown: dashes and its age instead.
    static let staleAfter: TimeInterval = 15 * 60
    /// A reading stamped slightly ahead of the clock is accepted as new; further ahead is not trusted.
    static let futureTolerance: TimeInterval = 5 * 60

    /// False when nothing has been published: the complication then shows the plain Trio icon.
    let hasData: Bool
    /// True when the reading is 15 minutes old or older (or dated impossibly far in the future).
    let isStale: Bool
    /// The number, or "--" when stale or absent.
    let glucose: String
    /// Trend arrow, empty when stale, absent or unknown.
    let arrow: String
    /// Signed change, empty when stale, absent or unknown.
    let delta: String
    /// "mg/dL" or "mmol/L"; empty without data.
    let units: String
    /// Age of the reading: "now", "4m", "17m", "2h", "3d". Empty without data.
    let age: String
    let offworld: Bool

    init(snapshot: WatchComplicationSnapshot?, at date: Date) {
        guard let snapshot else {
            hasData = false
            isStale = true
            glucose = Self.placeholder
            arrow = ""
            delta = ""
            units = ""
            age = ""
            offworld = false
            return
        }
        let seconds = date.timeIntervalSince(snapshot.readingDate)
        let stale = seconds >= Self.staleAfter || seconds < -Self.futureTolerance
        hasData = true
        isStale = stale
        glucose = stale ? Self.placeholder : snapshot.glucose
        arrow = stale ? "" : Self.arrow(for: snapshot.trend)
        delta = stale ? "" : snapshot.delta
        units = snapshot.units
        age = Self.ageText(seconds: seconds)
        offworld = snapshot.offworld
    }

    /// One line for the inline family and the corner label: "112 → +2 · 4m", or "-- · 17m old".
    var line: String {
        guard hasData else { return "Trio \(Self.placeholder)" }
        if isStale { return "\(Self.placeholder) · \(age) old" }
        return ([glucose, arrow, delta].filter { !$0.isEmpty }.joined(separator: " ")) + " · \(age)"
    }

    /// Arrow, change and age without the number: "→ +2 · 4m", or "17m old" when stale.
    var detail: String {
        guard hasData else { return "" }
        if isStale { return "\(age) old" }
        let lead = [arrow, delta].filter { !$0.isEmpty }.joined(separator: " ")
        return lead.isEmpty ? age : "\(lead) · \(age)"
    }

    static func arrow(for trend: String?) -> String {
        switch trend {
        case "TripleUp": return "⇈"
        case "DoubleUp": return "⇈"
        case "SingleUp": return "↑"
        case "FortyFiveUp": return "↗"
        case "Flat": return "→"
        case "FortyFiveDown": return "↘"
        case "SingleDown": return "↓"
        case "DoubleDown": return "⇊"
        case "TripleDown": return "⇊"
        default: return ""
        }
    }

    /// Whole minutes under an hour, whole hours under two days, then whole days. A reading from the
    /// future (clock skew) counts as "now".
    static func ageText(seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 48 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}

// MARK: - Timeline

enum WatchComplicationTimeline {
    /// How long after its last planned entry the complication asks WidgetKit to read the store again,
    /// in case no reload request from the watch app arrived.
    static let recheckInterval: TimeInterval = 15 * 60

    /// Dates the complication timeline needs entries for, in order, starting with `now`:
    /// each whole minute of the reading's age up to the 15-minute mark (so the age stays right and the
    /// number turns into "--" exactly then, with no further word from the app), then 20, 30, 45 and 60
    /// minutes and each hour up to 12 (so the age under the dashes keeps counting).
    static func dates(readingDate: Date?, now: Date) -> [Date] {
        guard let readingDate, readingDate <= now.addingTimeInterval(WatchComplicationDisplay.futureTolerance)
        else { return [now] }
        let staleMinute = Int(WatchComplicationDisplay.staleAfter / 60)
        let minutes = Array(1 ... staleMinute) + [20, 30, 45] + (1 ... 12).map { $0 * 60 }
        let later = minutes
            .map { readingDate.addingTimeInterval(TimeInterval($0) * 60) }
            .filter { $0 > now }
        return [now] + later
    }

    /// When WidgetKit should ask for a new timeline if the watch app has not requested one sooner.
    static func reloadDate(afterLastEntry lastEntry: Date, now: Date) -> Date {
        max(lastEntry, now).addingTimeInterval(recheckInterval)
    }
}
