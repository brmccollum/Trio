import Foundation
import Testing

@testable import Trio

/// Tests for the display-only Baysyl brief: defensive decoding (the `watch` object included), the read
/// policy and the watch payload with its fallback.
@Suite("Baysyl brief tests") struct BaysylBriefTests {
    private func decode(_ json: String) -> Result<BaysylBrief, BaysylBriefDecodeError> {
        BaysylBriefDecoder.decode(Data(json.utf8))
    }

    private let good = """
    {"v":1,"updated":"2026-11-28T14:20:00Z","headline":"Flat night, one low after the paddle",
     "items":[{"title":"High temp target before a paddle","percent":75,"detail":"Four lows in five days."},
              {"title":"Afternoon ratio","percent":null,"detail":"Watching."}],
     "test":{"title":"No-bolus Sludge","predict":"Peak 150 at 110 min"},
     "today":"Pod hour 60 at 11:42 am","somethingNew":{"a":[1,2,3]}}
    """

    @Test("A version 1 brief decodes, unknown fields ignored") func goodBrief() throws {
        let brief = try decode(good).get()
        #expect(brief.headline == "Flat night, one low after the paddle")
        #expect(brief.items.count == 2)
        #expect(
            brief
                .items[0] == .init(title: "High temp target before a paddle", percent: 75, detail: "Four lows in five days.")
        )
        #expect(brief.items[1].percent == nil)
        #expect(brief.test == .init(title: "No-bolus Sludge", predict: "Peak 150 at 110 min"))
        #expect(brief.today == "Pod hour 60 at 11:42 am")
        #expect(brief.updated == Date(timeIntervalSince1970: 1_795_875_600))
    }

    @Test("Optional parts may be missing") func minimalBrief() throws {
        let brief = try decode(#"{"v":1,"headline":"Hello"}"#).get()
        #expect(brief.items.isEmpty)
        #expect(brief.test == nil)
        #expect(brief.today == nil)
        #expect(brief.updated == nil)
    }

    @Test("Fractional-second and unparsable times") func times() throws {
        let fractional = try decode(#"{"v":1,"headline":"x","updated":"2026-11-28T14:20:00.250Z"}"#).get()
        #expect(fractional.updated != nil)
        let bad = try decode(#"{"v":1,"headline":"x","updated":"yesterday"}"#).get()
        #expect(bad.updated == nil)
        let number = try decode(#"{"v":1,"headline":"x","updated":12345}"#).get()
        #expect(number.updated == nil)
    }

    @Test("Malformed files are refused with a reason") func malformed() {
        #expect(decode("") == .failure(.notJSON))
        #expect(decode("{\"v\":1,\"headline\":") == .failure(.notJSON))
        #expect(decode("[1,2,3]") == .failure(.wrongShape))
        #expect(decode(#"{"headline":"no version"}"#) == .failure(.unsupportedVersion))
        #expect(decode(#"{"v":2,"headline":"newer"}"#) == .failure(.unsupportedVersion))
        #expect(decode(#"{"v":"1","headline":"text version"}"#) == .failure(.unsupportedVersion))
        #expect(decode(#"{"v":true,"headline":"bool version"}"#) == .failure(.unsupportedVersion))
        #expect(decode(#"{"v":1}"#) == .failure(.noHeadline))
        #expect(decode(#"{"v":1,"headline":42}"#) == .failure(.noHeadline))
        #expect(decode(#"{"v":1,"headline":"   "}"#) == .failure(.noHeadline))
    }

    @Test("Fields of the wrong type are treated as absent, not fatal") func wrongTypes() throws {
        let brief = try decode("""
        {"v":1,"headline":"ok","items":[7,"text",{"detail":"no title"},{"title":"kept","percent":"80","detail":9},
         {"title":"bool percent","percent":true},{"title":"too big","percent":140},{"title":"fraction","percent":64.6}],
         "test":"not an object","today":["a"]}
        """).get()
        #expect(brief.items.map(\.title) == ["kept", "bool percent", "too big", "fraction"])
        #expect(brief.items.map(\.percent) == [nil, nil, nil, 65])
        #expect(brief.items[0].detail == "")
        #expect(brief.test == nil)
        #expect(brief.today == nil)

        let itemsNotArray = try decode(#"{"v":1,"headline":"ok","items":{"title":"x"}}"#).get()
        #expect(itemsNotArray.items.isEmpty)
        let testWithoutTitle = try decode(#"{"v":1,"headline":"ok","test":{"predict":"p"}}"#).get()
        #expect(testWithoutTitle.test == nil)
    }

    @Test("Oversized content is capped: 300 characters a string, 6 items") func oversized() throws {
        let long = String(repeating: "a", count: 1000)
        let items = (1 ... 20).map { #"{"title":"item \#($0) \#(long)","percent":50,"detail":"\#(long)"}"# }
            .joined(separator: ",")
        let brief = try decode(
            #"{"v":1,"headline":"\#(long)","items":[\#(items)],"test":{"title":"\#(long)","predict":"\#(long)"},"today":"\#(long)"}"#
        ).get()
        #expect(brief.headline.count == 300)
        #expect(brief.headline.hasSuffix("…"))
        #expect(brief.items.count == 6)
        #expect(brief.items.allSatisfy { $0.title.count == 300 && $0.detail.count == 300 })
        #expect(brief.items.first?.title.hasPrefix("item 1 ") == true)
        #expect(brief.test?.title.count == 300)
        #expect(brief.test?.predict.count == 300)
        #expect(brief.today?.count == 300)
    }

    @Test("A file over the size limit is not parsed at all") func tooLarge() {
        let padding = String(repeating: " ", count: BaysylBriefDecoder.maxBytes)
        #expect(decode(#"{"v":1,"headline":"x"}"# + padding) == .failure(.tooLarge))
    }

    @Test("Line breaks are flattened and short strings are left alone") func flattening() throws {
        let brief = try decode(#"{"v":1,"headline":"  one\ntwo\r\nthree  "}"#).get()
        #expect(brief.headline == "one two  three")
        #expect(BaysylBriefDecoder.cap("abc", limit: 3) == "abc")
        #expect(BaysylBriefDecoder.cap("abcd", limit: 3) == "ab…")
        #expect(BaysylBriefDecoder.cap("abcd", limit: 0) == "")
    }

    @Test("The stored form round-trips") func storedRoundTrip() throws {
        let brief = try decode(good).get()
        let data = try JSONEncoder().encode(brief)
        #expect(try JSONDecoder().decode(BaysylBrief.self, from: data) == brief)
    }

    @Test("The store keeps the last good brief") func store() throws {
        let name = "BaysylBriefTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let brief = try decode(good).get()

        let store = BaysylBriefStore(defaults: defaults)
        #expect(store.lastGood == nil)
        #expect(store.hasFolder == false)
        store.save(brief, readAt: Date(timeIntervalSince1970: 1000))
        #expect(store.lastGood == brief)
        // A second store over the same defaults reads it back from disk form.
        #expect(BaysylBriefStore(defaults: defaults).lastGood == brief)
        #expect(BaysylBriefStore(defaults: defaults).lastGoodReadAt == Date(timeIntervalSince1970: 1000))

        store.setFolder(bookmark: Data([1, 2, 3]), name: "Baysyl")
        #expect(store.hasFolder)
        #expect(store.folderName == "Baysyl")
    }

    // MARK: Read policy

    @Test("Reads need the switch, a finished launch and a folder") func policyGates() {
        let now = Date(timeIntervalSince1970: 10000)
        func allows(addOn: Bool = true, finished: Bool = true, folder: Bool = true) -> Bool {
            BaysylBriefReadPolicy.allowsRead(
                trigger: .foreground, addOnOn: addOn, launchFinished: finished, hasFolder: folder,
                lastAttempt: nil, now: now
            )
        }
        #expect(allows())
        #expect(!allows(addOn: false))
        #expect(!allows(finished: false))
        #expect(!allows(folder: false))
    }

    @Test("The timer reads at most every 15 minutes; the foreground at most once a minute") func policyThrottle() {
        let last = Date(timeIntervalSince1970: 10000)
        func allows(_ trigger: BaysylBriefReadPolicy.Trigger, after seconds: TimeInterval) -> Bool {
            BaysylBriefReadPolicy.allowsRead(
                trigger: trigger, addOnOn: true, launchFinished: true, hasFolder: true,
                lastAttempt: last, now: last.addingTimeInterval(seconds)
            )
        }
        #expect(!allows(.timer, after: 14 * 60 + 59))
        #expect(allows(.timer, after: 15 * 60))
        #expect(!allows(.foreground, after: 59))
        #expect(allows(.foreground, after: 60))
        #expect(allows(.user, after: 1))
        // A clock that went backwards does not block reads.
        #expect(allows(.timer, after: -500))
    }

    // MARK: Watch payload

    // MARK: The `watch` object

    @Test("The watch object decodes: a now line and tagged tests") func watchObject() throws {
        let brief = try decode("""
        {"v":1,"headline":"h","watch":{"now":"Pod hour 60 at 11:42 am","tests":[
          {"tag":"RUN","do":"Temp target 150 before the mile"},{"tag":"sludge","do":"No bolus, 60%","extra":1}],
          "future":true}}
        """).get()
        #expect(brief.watch == .init(
            now: "Pod hour 60 at 11:42 am",
            tests: [
                .init(tag: "RUN", action: "Temp target 150 before the mile"),
                .init(tag: "SLUDGE", action: "No bolus, 60%")
            ]
        ))
        // A brief without the object has none, and one stored before the field existed still decodes.
        #expect(try decode(good).get().watch == nil)
        let old = Data(#"{"headline":"h","items":[]}"#.utf8)
        #expect(try JSONDecoder().decode(BaysylBrief.self, from: old).watch == nil)
        // The stored form keeps it.
        let data = try JSONEncoder().encode(brief)
        #expect(try JSONDecoder().decode(BaysylBrief.self, from: data) == brief)
    }

    @Test("Watch object limits: now 60, do 40, tag one word of 8, five tests") func watchLimits() throws {
        let long = String(repeating: "c", count: 200)
        let tests = (1 ... 9).map { #"{"tag":"t\#($0)","do":"\#($0) \#(long)"}"# }.joined(separator: ",")
        let watch = try #require(
            try decode(#"{"v":1,"headline":"h","watch":{"now":"\#(long)","tests":[\#(tests)]}}"#).get().watch
        )
        #expect(watch.now?.count == 60)
        #expect(watch.now?.hasSuffix("…") == true)
        #expect(watch.tests.count == 5)
        #expect(watch.tests.map(\.tag) == ["T1", "T2", "T3", "T4", "T5"])
        #expect(watch.tests.allSatisfy { $0.action.count == 40 && $0.action.hasSuffix("…") })

        #expect(BaysylBriefDecoder.tag("late food") == "LATE")
        #expect(BaysylBriefDecoder.tag("  pod-day3 ") == "PODDAY3")
        #expect(BaysylBriefDecoder.tag("extraordinarily") == "EXTRAORD")
        #expect(BaysylBriefDecoder.tag("!!") == nil)
        #expect(BaysylBriefDecoder.tag("") == nil)
        #expect(BaysylBriefDecoder.tag(7) == nil)
    }

    @Test("Watch object: wrong types are absent, never fatal") func watchWrongTypes() throws {
        func watch(_ json: String) throws -> BaysylBrief.Watch? {
            try decode(#"{"v":1,"headline":"h","watch":\#(json)}"#).get().watch
        }
        #expect(try watch(#""text""#) == nil)
        #expect(try watch("[1,2]") == nil)
        #expect(try watch("null") == nil)
        #expect(try watch("{}") == nil)
        #expect(try watch(#"{"now":5,"tests":"none"}"#) == nil)
        #expect(try watch(#"{"now":"   ","tests":[]}"#) == nil)
        #expect(try watch(#"{"now":"only now","tests":{"tag":"A","do":"b"}}"#) == .init(now: "only now", tests: []))
        // A test needs a usable "do"; a missing or unusable tag becomes "TEST".
        let mixed = try #require(try watch("""
        {"tests":[7,"x",{"tag":"RUN"},{"tag":"RUN","do":9},{"tag":"RUN","do":" "},{"do":"no tag"},
                  {"tag":12,"do":"number tag"},{"tag":"--","do":"symbols"},{"tag":"POD","do":"kept\\nflat"}]}
        """))
        #expect(mixed.now == nil)
        #expect(mixed.tests == [
            .init(tag: "TEST", action: "no tag"),
            .init(tag: "TEST", action: "number tag"),
            .init(tag: "TEST", action: "symbols"),
            .init(tag: "POD", action: "kept flat")
        ])
    }

    // MARK: Watch payload

    @Test("The watch payload uses the watch object when the brief has one") func watchPayload() throws {
        var brief = try decode(good).get()
        brief.watch = .init(
            now: "Pod hour 60 at 11:42 am",
            tests: [.init(tag: "RUN", action: "Temp target 150 before the mile"), .init(tag: "POD", action: "Change it")]
        )
        let watch = BaysylWatchBrief(brief)
        #expect(watch.now == "Pod hour 60 at 11:42 am")
        #expect(watch.tests == [
            .init(tag: "RUN", action: "Temp target 150 before the mile"),
            .init(tag: "POD", action: "Change it")
        ])

        let dictionary = watch.dictionary
        #expect(Set(dictionary.keys) == [
            WatchMessageKeys.baysylBriefNow, WatchMessageKeys.baysylBriefTests, WatchMessageKeys.baysylBriefUpdated
        ])
        #expect(dictionary[WatchMessageKeys.baysylBriefNow] as? String == "Pod hour 60 at 11:42 am")
        let tests = try #require(dictionary[WatchMessageKeys.baysylBriefTests] as? [[String: String]])
        #expect(tests == [
            [WatchMessageKeys.baysylBriefTestTag: "RUN", WatchMessageKeys.baysylBriefTestDo: "Temp target 150 before the mile"],
            [WatchMessageKeys.baysylBriefTestTag: "POD", WatchMessageKeys.baysylBriefTestDo: "Change it"]
        ])
        #expect(dictionary[WatchMessageKeys.baysylBriefUpdated] as? TimeInterval == 1_795_875_600)
    }

    @Test("Without a watch object the page is derived from the test and the item titles") func watchFallback() throws {
        let derived = BaysylWatchBrief(try decode(good).get())
        #expect(derived.now == "Pod hour 60 at 11:42 am")
        #expect(derived.tests == [
            .init(tag: "TEST", action: "No-bolus Sludge"),
            .init(tag: "NOTE", action: "High temp target before a paddle"),
            .init(tag: "NOTE", action: "Afternoon ratio")
        ])

        // No today line: the headline, capped at 60. No test: item titles only. Nothing at all: no tests.
        let long = String(repeating: "b", count: 300)
        let bare = BaysylWatchBrief(BaysylBrief(
            updated: nil,
            headline: long,
            items: (1 ... 6).map { .init(title: "t\($0) \(long)", percent: 50, detail: long) },
            test: nil,
            today: nil
        ))
        #expect(bare.now?.count == 60)
        #expect(bare.tests.count == 5)
        #expect(bare.tests.allSatisfy { $0.tag == "NOTE" && $0.action.count == 40 })
        #expect(bare.tests.first?.action.hasPrefix("t1 ") == true)
        #expect(bare.dictionary[WatchMessageKeys.baysylBriefUpdated] == nil)
        let minimal = BaysylWatchBrief(try decode(#"{"v":1,"headline":"Hello"}"#).get())
        #expect(minimal.now == "Hello")
        #expect(minimal.tests.isEmpty)

        // Each part falls back by itself.
        var nowOnly = try decode(good).get()
        nowOnly.watch = .init(now: "Just this", tests: [])
        #expect(BaysylWatchBrief(nowOnly).now == "Just this")
        #expect(BaysylWatchBrief(nowOnly).tests.first == .init(tag: "TEST", action: "No-bolus Sludge"))
        var testsOnly = try decode(good).get()
        testsOnly.watch = .init(now: nil, tests: [.init(tag: "RUN", action: "Go")])
        #expect(BaysylWatchBrief(testsOnly).now == "Pod hour 60 at 11:42 am")
        #expect(BaysylWatchBrief(testsOnly).tests == [.init(tag: "RUN", action: "Go")])
    }

    @Test("The largest watch payload stays small and is property-list only") func watchPayloadSize() throws {
        let long = String(repeating: "w", count: 300)
        let tests = (1 ... 9).map { _ in #"{"tag":"\#(long)","do":"\#(long)"}"# }.joined(separator: ",")
        let jobs = (1 ... 9).map { _ in #"{"tag":"\#(long)","last":"\#(long)","ok":false}"# }.joined(separator: ",")
        let brief = try decode(
            #"{"v":1,"updated":"2026-11-28T14:20:00Z","headline":"\#(long)","watch":{"now":"\#(long)","tests":[\#(tests)]},"jobs":[\#(jobs)]}"#
        ).get()
        let dictionary = BaysylWatchBrief(brief).dictionary
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        #expect(BaysylWatchBrief(brief).jobs.count == 6)
        #expect(data.count < 1400)
    }

    // MARK: Jobs

    @Test("Jobs decode: tag kept and upper-cased, last capped, ok a real boolean") func jobs() throws {
        let brief = try decode("""
        {"v":1,"headline":"h","jobs":[{"tag":"5 min","last":"running","ok":true},
          {"tag":"DEEP","last":"9:49 am","ok":false,"more":1}]}
        """).get()
        #expect(brief.jobs == [
            .init(tag: "5 MIN", last: "running", ok: true),
            .init(tag: "DEEP", last: "9:49 am", ok: false)
        ])
        #expect(try decode(good).get().jobs == nil)
        // Stored form: round-trips, and a brief stored before the field existed still decodes.
        let data = try JSONEncoder().encode(brief)
        #expect(try JSONDecoder().decode(BaysylBrief.self, from: data) == brief)
        let old = Data(#"{"headline":"h","items":[]}"#.utf8)
        #expect(try JSONDecoder().decode(BaysylBrief.self, from: old).jobs == nil)
    }

    @Test("Jobs: wrong types skip the row, six rows at most, limits 9 and 16") func jobsDefensive() throws {
        func jobs(_ json: String) throws -> [BaysylBrief.Job]? {
            try decode(#"{"v":1,"headline":"h","jobs":\#(json)}"#).get().jobs
        }
        #expect(try jobs(#""text""#) == nil)
        #expect(try jobs(#"{"tag":"A","last":"b","ok":true}"#) == nil)
        #expect(try jobs("[]") == nil)
        #expect(try jobs("null") == nil)
        let mixed = try #require(try jobs("""
        [7,"x",{"tag":"A","last":"b"},{"tag":"A","last":"b","ok":1},{"tag":"A","last":"b","ok":"true"},
         {"tag":5,"last":"b","ok":true},{"tag":"A","last":9,"ok":true},{"tag":" ","last":"b","ok":true},
         {"last":"b","ok":true},{"tag":"kept","last":"now","ok":false}]
        """))
        #expect(mixed == [.init(tag: "KEPT", last: "now", ok: false)])

        let long = String(repeating: "z", count: 60)
        let rows = (1 ... 9).map { #"{"tag":"j\#($0) \#(long)","last":"\#(long)","ok":true}"# }.joined(separator: ",")
        let many = try #require(try jobs("[\(rows)]"))
        #expect(many.count == 6)
        #expect(many.map { $0.tag.prefix(2) } == ["J1", "J2", "J3", "J4", "J5", "J6"])
        #expect(many.allSatisfy { $0.tag.count == 9 && $0.last.count == 16 })
        #expect(try jobs(#"[{"tag":"nightly  job","last":"x","ok":true}]"#)?.first?.tag == "NIGHTLY")
    }

    @Test("Jobs reach the watch payload; none means no key") func jobsPayload() throws {
        let brief = try decode("""
        {"v":1,"headline":"h","jobs":[{"tag":"5 MIN","last":"running","ok":true},{"tag":"DEEP","last":"9:49 am","ok":false}]}
        """).get()
        let watch = BaysylWatchBrief(brief)
        #expect(watch.jobs == [
            .init(tag: "5 MIN", last: "running", ok: true),
            .init(tag: "DEEP", last: "9:49 am", ok: false)
        ])
        let rows = try #require(watch.dictionary[WatchMessageKeys.baysylBriefJobs] as? [[String: Any]])
        #expect(rows.count == 2)
        #expect(rows[0][WatchMessageKeys.baysylBriefJobTag] as? String == "5 MIN")
        #expect(rows[0][WatchMessageKeys.baysylBriefJobLast] as? String == "running")
        #expect(rows[0][WatchMessageKeys.baysylBriefJobOK] as? Bool == true)
        #expect(rows[1][WatchMessageKeys.baysylBriefJobOK] as? Bool == false)

        let none = BaysylWatchBrief(try decode(good).get())
        #expect(none.jobs.isEmpty)
        #expect(none.dictionary[WatchMessageKeys.baysylBriefJobs] == nil)
    }

    @Test("Settings line") func settingsLine() {
        typealias Section = BaysylAddOnsSettingsSection
        #expect(Section.briefStatusLine(folderName: nil, lastRead: nil, status: "") == "No folder chosen.")
        #expect(Section.briefStatusLine(folderName: "Baysyl", lastRead: nil, status: "") == "Folder: Baysyl. No brief read yet.")
        #expect(
            Section.briefStatusLine(folderName: "Baysyl", lastRead: nil, status: "No brief.json in that folder yet.")
                == "Folder: Baysyl. No brief.json in that folder yet."
        )
    }
}
