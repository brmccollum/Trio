import Foundation

// The Baysyl brief: a small text file (`brief.json`) written by the Mac into a folder in iCloud Drive and read
// by the phone for display.
//
// Display only. Nothing in a brief is read by the algorithm, the pump, the CGM or any dosing code, and nothing
// in it is ever turned into an entry or a setting. This file is pure: no I/O, no clock.

/// One brief, after defensive decoding. Every string is already capped and flattened.
struct BaysylBrief: Codable, Equatable {
    struct Item: Codable, Equatable {
        var title: String
        /// 0 to 100, or nil when the file gave none (or gave something that is not a percent).
        var percent: Int?
        var detail: String
    }

    struct Test: Codable, Equatable {
        var title: String
        var predict: String
    }

    /// What the Mac wrote for the watch's Baysyl page: one short line and a list of tests to run.
    struct Watch: Codable, Equatable {
        struct Test: Codable, Equatable {
            /// One upper-case word: "RUN", "SLUDGE", "BASAL", ...
            var tag: String
            /// What to do, in a few words. JSON key "do".
            var action: String

            enum CodingKeys: String, CodingKey {
                case tag
                case action = "do"
            }
        }

        var now: String?
        var tests: [Test]
    }

    var updated: Date?
    var headline: String
    var items: [Item]
    var test: Test?
    var today: String?
    /// nil when the file had no usable `watch` object; the watch page is then derived, see `BaysylWatchBrief`.
    var watch: Watch?
    /// The Mac's scheduled jobs and whether each ran on time. nil when the file gave no usable row.
    var jobs: [Job]?
    /// When the Mac last wrote the file even though nothing in it changed (JSON key "alive"). `updated` only
    /// moves when the content does, so this is the better sign that the Mac is running. nil when not given.
    var alive: Date?
    /// Suggested schedules for the basal, ISF and carb ratio editors (JSON key "suggestions"). nil when absent.
    /// Display until the user reviews one and loads it into an editor; the editor's own Save stores it. Every
    /// rule is checked on the phone (`BaysylSettingsSuggestionCheck`), never trusted from the file.
    var suggestions: [BaysylSettingsSuggestion]? = nil
    /// Baysyl's take on single settings, shown under each setting on its own page (JSON key "takes"; build 31).
    /// Text only: nothing here is ever loaded into a setting. nil when absent.
    var takes: [BaysylSettingTake]? = nil

    /// The Mac's last sign of life in this brief: `alive` when the file has one, otherwise `updated`.
    var checkIn: Date? { alive ?? updated }

    /// One scheduled job on the Mac: a short name, when it last ran (as text) and whether that is on time.
    struct Job: Codable, Equatable {
        var tag: String
        var last: String
        var ok: Bool
    }
}

enum BaysylBriefDecodeError: Error, Equatable {
    case tooLarge
    case notJSON
    case wrongShape
    case unsupportedVersion
    case noHeadline

    var message: String {
        switch self {
        case .tooLarge: return "brief.json is too large"
        case .notJSON: return "brief.json is not valid JSON"
        case .wrongShape: return "brief.json is not a brief"
        case .unsupportedVersion: return "brief.json is a version this build does not read"
        case .noHeadline: return "brief.json has no headline"
        }
    }
}

enum BaysylBriefDecoder {
    static let fileName = "brief.json"
    static let supportedVersion = 1
    /// A brief is a few hundred bytes. Anything beyond this is not read at all.
    static let maxBytes = 64 * 1024
    static let maxStringLength = 300
    static let maxItems = 6
    /// Limits of the optional `watch` object.
    static let maxWatchTests = 5
    static let watchNowLimit = 60
    static let watchTagLimit = 8
    static let watchDoLimit = 40
    /// The tag of a watch test that came without one.
    static let defaultWatchTag = "TEST"
    /// Limits of the optional `jobs` array.
    static let maxJobs = 6
    static let jobTagLimit = 9
    static let jobLastLimit = 16

    /// Reads schema version 1. Unknown fields are ignored; a field of the wrong type is treated as absent;
    /// strings are capped at `maxStringLength`; at most `maxItems` items are kept. Never throws or traps.
    static func decode(_ data: Data) -> Result<BaysylBrief, BaysylBriefDecodeError> {
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return .failure(.notJSON)
        }
        guard let root = object as? [String: Any] else { return .failure(.wrongShape) }
        guard let version = integer(root["v"]), version == supportedVersion else {
            return .failure(.unsupportedVersion)
        }
        guard let headline = string(root["headline"]) else { return .failure(.noHeadline) }

        var items: [BaysylBrief.Item] = []
        for case let raw as [String: Any] in (root["items"] as? [Any]) ?? [] {
            guard items.count < maxItems else { break }
            guard let title = string(raw["title"]) else { continue }
            items.append(
                BaysylBrief.Item(title: title, percent: percent(raw["percent"]), detail: string(raw["detail"]) ?? "")
            )
        }

        var test: BaysylBrief.Test?
        if let raw = root["test"] as? [String: Any], let title = string(raw["title"]) {
            test = BaysylBrief.Test(title: title, predict: string(raw["predict"]) ?? "")
        }

        return .success(
            BaysylBrief(
                updated: (root["updated"] as? String).flatMap(date(fromISO:)),
                headline: headline,
                items: items,
                test: test,
                today: string(root["today"]),
                watch: watch(root["watch"]),
                jobs: jobs(root["jobs"]),
                alive: (root["alive"] as? String).flatMap(date(fromISO:)),
                suggestions: BaysylSettingsSuggestionDecoder.decode(root["suggestions"]),
                takes: BaysylSettingTakes.decode(root["takes"])
            )
        )
    }

    /// The optional `jobs` array: `[{"tag": "5 MIN", "last": "running", "ok": true}]`. A row needs all three
    /// parts with the right types (`ok` a JSON boolean, not 0/1 and not text) or it is skipped. The tag is kept
    /// as given (spaces and digits included), upper-cased and cut at 9 characters; `last` is capped at 16; at
    /// most 6 rows are kept. No usable row is the same as no array.
    static func jobs(_ value: Any?) -> [BaysylBrief.Job]? {
        var jobs: [BaysylBrief.Job] = []
        for case let raw as [String: Any] in (value as? [Any]) ?? [] {
            guard jobs.count < maxJobs else { break }
            guard let tag = string(raw["tag"]),
                  let last = string(raw["last"], limit: jobLastLimit),
                  let number = raw["ok"] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
            else { continue }
            let shortTag = String(tag.uppercased().prefix(jobTagLimit)).trimmingCharacters(in: .whitespaces)
            jobs.append(BaysylBrief.Job(tag: shortTag, last: last, ok: number.boolValue))
        }
        return jobs.isEmpty ? nil : jobs
    }

    /// The optional `watch` object: `{"now": text, "tests": [{"tag": word, "do": text}]}`. `now` is capped at
    /// 60 characters, `do` at 40, a tag is one upper-case word of at most 8 characters, at most 5 tests are
    /// kept. A test without a usable `do` is skipped; one without a usable tag gets "TEST". Anything of the
    /// wrong type is treated as absent, and an object with neither part is no object at all.
    static func watch(_ value: Any?) -> BaysylBrief.Watch? {
        guard let raw = value as? [String: Any] else { return nil }
        var tests: [BaysylBrief.Watch.Test] = []
        for case let entry as [String: Any] in (raw["tests"] as? [Any]) ?? [] {
            guard tests.count < maxWatchTests else { break }
            guard let action = string(entry["do"], limit: watchDoLimit) else { continue }
            tests.append(BaysylBrief.Watch.Test(tag: tag(entry["tag"]) ?? defaultWatchTag, action: action))
        }
        let now = string(raw["now"], limit: watchNowLimit)
        guard now != nil || !tests.isEmpty else { return nil }
        return BaysylBrief.Watch(now: now, tests: tests)
    }

    /// The first word of a string, upper-cased, letters and digits only, at most 8 characters (cut, no "…").
    static func tag(_ value: Any?) -> String? {
        guard let text = string(value) else { return nil }
        let word = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
        let clean = String(word.uppercased().filter { $0.isLetter || $0.isNumber }.prefix(watchTagLimit))
        return clean.isEmpty ? nil : clean
    }

    /// A non-empty string, flattened to one line and capped. nil for anything else.
    static func string(_ value: Any?, limit: Int = maxStringLength) -> String? {
        guard let text = value as? String else { return nil }
        let flat = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return nil }
        return cap(flat, limit: limit)
    }

    /// Never longer than `limit` characters; a cut text ends in "…".
    static func cap(_ text: String, limit: Int) -> String {
        guard limit > 0 else { return "" }
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// A whole number given as a JSON number (not true/false, not text).
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, abs(double) < 1_000_000, double == double.rounded() else { return nil }
        return Int(double)
    }

    /// 0 to 100 as a JSON number; a fraction is rounded. Anything else is "no percent".
    static func percent(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double >= 0, double <= 100 else { return nil }
        return Int(double.rounded())
    }

    static func date(fromISO text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}

// MARK: - Watch payload

/// What is sent to the watch's Baysyl page: one short "now" line and up to five tests, each a tag and a few
/// words, plus up to six job rows. No headline, no percents, no detail text: the payload stays about a kilobyte
/// at the very most.
struct BaysylWatchBrief: Codable, Hashable, Sendable {
    struct Test: Codable, Hashable, Sendable {
        var tag: String
        var action: String
    }

    static let maxTests = BaysylBriefDecoder.maxWatchTests
    static let nowLimit = BaysylBriefDecoder.watchNowLimit
    static let doLimit = BaysylBriefDecoder.watchDoLimit
    /// Tags used when the brief has no `watch` object and the page is derived from its other parts.
    static let fallbackTestTag = BaysylBriefDecoder.defaultWatchTag
    static let fallbackItemTag = "NOTE"

    struct Job: Codable, Hashable, Sendable {
        var tag: String
        var last: String
        var ok: Bool
    }

    static let maxJobs = BaysylBriefDecoder.maxJobs

    var now: String?
    var tests: [Test]
    /// The Mac's scheduled jobs; empty when the brief has none.
    var jobs: [Job] = []
    /// Seconds since 1970.
    var updated: TimeInterval?
    /// Seconds since 1970 of the Mac's last check-in, only while the phone knows Baysyl has gone quiet
    /// (see `BaysylQuiet`). nil otherwise: the watch then shows no "quiet" line.
    var quietSince: TimeInterval?

    /// Uses the brief's `watch` object where it has one. A part it does not give is derived:
    /// tests from `test.title` (tag "TEST") followed by the item titles (tag "NOTE"), `now` from `today`,
    /// or else from the headline. Everything is capped again here, whatever the source.
    init(_ brief: BaysylBrief, quietSince: Date? = nil) {
        self.quietSince = quietSince?.timeIntervalSince1970
        let cap = BaysylBriefDecoder.cap
        var tests = (brief.watch?.tests ?? []).map { Test(tag: $0.tag, action: cap($0.action, Self.doLimit)) }
        if tests.isEmpty {
            if let test = brief.test {
                tests.append(Test(tag: Self.fallbackTestTag, action: cap(test.title, Self.doLimit)))
            }
            tests += brief.items.map { Test(tag: Self.fallbackItemTag, action: cap($0.title, Self.doLimit)) }
        }
        self.tests = Array(tests.prefix(Self.maxTests))
        now = cap(brief.watch?.now ?? brief.today ?? brief.headline, Self.nowLimit)
        jobs = (brief.jobs ?? []).prefix(Self.maxJobs).map {
            Job(
                tag: String($0.tag.prefix(BaysylBriefDecoder.jobTagLimit)),
                last: cap($0.last, BaysylBriefDecoder.jobLastLimit),
                ok: $0.ok
            )
        }
        updated = brief.updated?.timeIntervalSince1970
    }

    /// Property-list values only, under `WatchMessageKeys`. Absent parts are left out.
    var dictionary: [String: Any] {
        var result: [String: Any] = [
            WatchMessageKeys.baysylBriefTests: tests.map {
                [WatchMessageKeys.baysylBriefTestTag: $0.tag, WatchMessageKeys.baysylBriefTestDo: $0.action]
            }
        ]
        if let now { result[WatchMessageKeys.baysylBriefNow] = now }
        if !jobs.isEmpty {
            result[WatchMessageKeys.baysylBriefJobs] = jobs.map { job -> [String: Any] in
                [
                    WatchMessageKeys.baysylBriefJobTag: job.tag,
                    WatchMessageKeys.baysylBriefJobLast: job.last,
                    WatchMessageKeys.baysylBriefJobOK: job.ok
                ]
            }
        }
        if let updated { result[WatchMessageKeys.baysylBriefUpdated] = updated }
        if let quietSince { result[WatchMessageKeys.baysylBriefQuietSince] = quietSince }
        return result
    }
}
