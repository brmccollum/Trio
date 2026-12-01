import Foundation
import SwiftUI
import Testing

@testable import Trio

/// Tests for the Coffee button: what a tap queues, the double-tap guard, and that the Nightscout record is an
/// inert Note (text and time only).
@Suite("Baysyl coffee button tests") struct BaysylCoffeeTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let name = "BaysylCoffeeTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    private static let utc = TimeZone(identifier: "UTC")!
    private static let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    /// 2026-11-29 22:14:07 UTC = 2:14:07 pm in Los Angeles.
    private static let tapTime = Date(timeIntervalSince1970: 1_795_990_447)

    // MARK: - The uploaded record is inert

    @Test("A tap produces one Note with the fixed text and no carbs, fat, protein or insulin") func recordIsInert() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let outbox = BaysylNoteOutbox(defaults: defaults)
        let log = BaysylCoffeeLog(defaults: defaults, outbox: outbox)

        #expect(log.tap(now: Self.tapTime) == .logged(Self.tapTime))

        // The same steps the outbox flush takes: waiting entries -> dated Note treatments -> JSON.
        let waiting = BaysylNoteOutbox.distinctTimes(outbox.entries)
        #expect(waiting.count == 1)
        let treatments = waiting.map { BaseNightscoutManager.datedNoteTreatment(note: $0.note, createdAt: $0.createdAt) }
        let treatment = try #require(treatments.first)

        #expect(treatment.eventType == .nsNote)
        #expect(treatment.notes == "Coffee: with cream")
        #expect(treatment.enteredBy == NightscoutTreatment.local)
        #expect(treatment.carbs == nil && treatment.fat == nil && treatment.protein == nil)
        #expect(treatment.insulin == nil && treatment.bolus == nil)
        #expect(treatment.duration == nil && treatment.rate == nil && treatment.absolute == nil)
        #expect(treatment.rawDuration == nil && treatment.rawRate == nil)
        #expect(treatment.targetTop == nil && treatment.targetBottom == nil)
        #expect(treatment.foodType == nil && treatment.fpuID == nil)
        #expect(treatment.glucose == nil && treatment.glucoseType == nil && treatment.units == nil)

        let data = try JSONCoding.encoder.encode(treatments)
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let object = try #require(array.first)
        // Exactly these four fields go over the wire.
        #expect(Set(object.keys) == ["eventType", "created_at", "enteredBy", "notes"])
        #expect(object["eventType"] as? String == "Note")
        #expect(object["enteredBy"] as? String == "Trio")
        #expect(object["notes"] as? String == "Coffee: with cream")
        // The time of the tap (the outbox keeps whole seconds).
        #expect((object["created_at"] as? String)?.hasPrefix("2026-11-29T22:14:07") == true)
        for field in [
            "carbs", "fat", "protein", "insulin", "bolus", "duration", "rate", "absolute", "raw_duration",
            "raw_rate", "targetTop", "targetBottom", "foodType", "fpuID", "glucose", "glucoseType", "units"
        ] {
            #expect(object[field] == nil, "\(field) must not be in a coffee Note")
        }
    }

    @Test("The Home chip is the same button: same glyph, the asked-for label, the same message time") func homeChip() {
        #expect(BaysylCoffeeHomeChip.accessibilityLabel == "Log coffee")
        #expect(BaysylCoffeeButton.symbol == "cup.and.saucer.fill")
        #expect(BaysylCoffee.messageDuration == 4)
    }

    @Test("The text is fixed") func fixedText() {
        #expect(BaysylCoffee.noteText == "Coffee: with cream")
        #expect(BaysylCoffee.repeatGuard == 20)
    }

    // MARK: - Double-tap guard

    @Test("A second tap within 20 seconds queues nothing; a later one does") func doubleTap() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let outbox = BaysylNoteOutbox(defaults: defaults)
        let log = BaysylCoffeeLog(defaults: defaults, outbox: outbox)
        let first = Self.tapTime

        #expect(log.lastLogged == nil)
        #expect(log.tap(now: first) == .logged(first))
        #expect(log.tap(now: first.addingTimeInterval(1)) == .alreadyLogged(first))
        #expect(log.tap(now: first.addingTimeInterval(19.9)) == .alreadyLogged(first))
        #expect(outbox.entries.count == 1)
        #expect(log.lastLogged == first)

        let second = first.addingTimeInterval(20)
        #expect(log.tap(now: second) == .logged(second))
        #expect(outbox.entries.map(\.note) == ["Coffee: with cream", "Coffee: with cream"])
        #expect(log.lastLogged == second)

        // The guard outlives the object (the screen is rebuilt each time it opens).
        let reopened = BaysylCoffeeLog(defaults: defaults, outbox: outbox)
        #expect(reopened.tap(now: second.addingTimeInterval(5)) == .alreadyLogged(second))
        #expect(outbox.entries.count == 2)
    }

    @Test("Decide: nothing before, inside the guard, at the edge, clock set back") func decide() {
        let now = Self.tapTime
        #expect(BaysylCoffee.decide(now: now, lastLogged: nil) == .logged(now))
        #expect(BaysylCoffee.decide(now: now, lastLogged: now) == .alreadyLogged(now))
        #expect(
            BaysylCoffee.decide(now: now, lastLogged: now.addingTimeInterval(-19)) ==
                .alreadyLogged(now.addingTimeInterval(-19))
        )
        #expect(BaysylCoffee.decide(now: now, lastLogged: now.addingTimeInterval(-20)) == .logged(now))
        // A last time in the future never blocks.
        #expect(BaysylCoffee.decide(now: now, lastLogged: now.addingTimeInterval(30)) == .logged(now))
    }

    // MARK: - Confirmation text

    @Test("Confirmation lines") func messages() {
        #expect(BaysylCoffee.timeText(Self.tapTime, timeZone: Self.losAngeles) == "2:14 pm")
        #expect(BaysylCoffee.timeText(Self.tapTime, timeZone: Self.utc) == "10:14 pm")
        #expect(BaysylCoffee.message(for: .logged(Self.tapTime), timeZone: Self.losAngeles) == "Coffee logged 2:14 pm")
        #expect(
            BaysylCoffee.message(for: .alreadyLogged(Self.tapTime), timeZone: Self.losAngeles) ==
                "Coffee already logged 2:14 pm"
        )
    }

    // MARK: - Switch and snapshot

    @Test("The switch: on by default, off when switched off, off in safe mode") func switchState() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BaysylCoffee.isButtonOn(defaults: defaults, safeMode: false))
        #expect(!BaysylCoffee.isButtonOn(defaults: defaults, safeMode: true))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).coffeeButton == true)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: true).coffeeButton == false)

        defaults.set(false, forKey: BaysylAddOns.coffeeButtonKey)
        #expect(!BaysylCoffee.isButtonOn(defaults: defaults, safeMode: false))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).coffeeButton == false)
    }

    @Test("The snapshot reports baysyl.coffeeButton and still decodes without it") func snapshotKey() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let state = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        let data = try JSONCoding.encoder.encode(state)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["coffeeButton"] as? Bool == true)

        // An object written by an earlier build has no such key.
        json.removeValue(forKey: "coffeeButton")
        let older = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONCoding.decoder.decode(BaysylAddOnState.self, from: older)
        #expect(decoded.coffeeButton == nil)
        #expect(decoded.widgetFeed == state.widgetFeed)
        // "sensor markers" and "workout markers" follow since the build that added them.
        #expect(decoded.reportLine.hasSuffix("theme off, sensor markers on, workout markers on"))
        #expect(state.reportLine.hasSuffix("theme off, coffee on, sensor markers on, workout markers on"))
    }

    // MARK: - Ledger, outbox rules and snapshot (build 20)

    private static var laCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        return calendar
    }

    @Test("The ledger counts taps per local day, keeps the day before and the last 20 times") func ledger() {
        let calendar = Self.laCalendar
        var ledger = BaysylCoffeeLedger()
        #expect(ledger.lastTap == nil)
        #expect(ledger.tapsToday(now: Self.tapTime, calendar: calendar) == 0)
        #expect(ledger.tapsYesterday(now: Self.tapTime, calendar: calendar) == 0)

        // Three taps on Nov 29 (2:14 pm, 3:14 pm, 11:59 pm Los Angeles).
        ledger.record(Self.tapTime, calendar: calendar)
        ledger.record(Self.tapTime.addingTimeInterval(3600), calendar: calendar)
        let lateEvening = Self.tapTime.addingTimeInterval(9 * 3600 + 45 * 60)
        ledger.record(lateEvening, calendar: calendar)
        #expect(ledger.day == "2026-11-29" && ledger.count == 3)
        #expect(ledger.tapsToday(now: lateEvening, calendar: calendar) == 3)

        // Past midnight with no tap yet: today 0, yesterday 3.
        let nextMorning = Self.tapTime.addingTimeInterval(17 * 3600)
        #expect(ledger.tapsToday(now: nextMorning, calendar: calendar) == 0)
        #expect(ledger.tapsYesterday(now: nextMorning, calendar: calendar) == 3)

        // A tap on Nov 30: today 1, yesterday still 3.
        ledger.record(nextMorning, calendar: calendar)
        #expect(ledger.day == "2026-11-30" && ledger.count == 1)
        #expect(ledger.previousDay == "2026-11-29" && ledger.previousCount == 3)
        #expect(ledger.tapsToday(now: nextMorning, calendar: calendar) == 1)
        #expect(ledger.tapsYesterday(now: nextMorning, calendar: calendar) == 3)
        #expect(ledger.lastTap == nextMorning)

        // Two days later with no tap in between: neither count is carried forward.
        let later = nextMorning.addingTimeInterval(2 * 86400)
        #expect(ledger.tapsToday(now: later, calendar: calendar) == 0)
        #expect(ledger.tapsYesterday(now: later, calendar: calendar) == 0)
        // A day was skipped: yesterday is 0, not the count of the last day with taps.
        ledger.record(later, calendar: calendar)
        #expect(ledger.tapsYesterday(now: later, calendar: calendar) == 0)

        // Only the last 60 times are kept; the day count keeps counting.
        var many = BaysylCoffeeLedger()
        for index in 0 ..< 70 {
            many.record(Self.tapTime.addingTimeInterval(Double(index) * 30), calendar: calendar)
        }
        #expect(BaysylCoffeeLedger.keptTaps == 60)
        #expect(many.taps.count == BaysylCoffeeLedger.keptTaps)
        #expect(many.taps.first == Self.tapTime.addingTimeInterval(10 * 30))
        #expect(many.count == 70)

        // And none older than 72 hours (the Home chart's whole history): a tap drops the ones before that.
        var old = BaysylCoffeeLedger()
        old.record(Self.tapTime, calendar: calendar)
        old.record(Self.tapTime.addingTimeInterval(71 * 3600), calendar: calendar)
        #expect(old.taps.count == 2)
        old.record(Self.tapTime.addingTimeInterval(73 * 3600), calendar: calendar)
        #expect(old.taps == [Self.tapTime.addingTimeInterval(71 * 3600), Self.tapTime.addingTimeInterval(73 * 3600)])

        // Survives the round trip through a property list, and nonsense decodes to an empty ledger.
        #expect(BaysylCoffeeLedger(stored: ledger.stored) == ledger)
        #expect(BaysylCoffeeLedger(stored: nil) == BaysylCoffeeLedger())
        #expect(BaysylCoffeeLedger(stored: ["taps": "x", "count": -4]) == BaysylCoffeeLedger())
    }

    @Test("A tap that queues a Note is counted; a guarded tap is not") func tapsAreCounted() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let outbox = BaysylNoteOutbox(defaults: defaults)
        let log = BaysylCoffeeLog(defaults: defaults, outbox: outbox, calendar: Self.laCalendar)
        #expect(log.ledger == BaysylCoffeeLedger())

        log.tap(now: Self.tapTime)
        log.tap(now: Self.tapTime.addingTimeInterval(5)) // inside the guard
        log.tap(now: Self.tapTime.addingTimeInterval(25)) // a deliberate second coffee
        #expect(log.ledger.count == 2)
        #expect(log.ledger.taps == [Self.tapTime, Self.tapTime.addingTimeInterval(25)])
        #expect(outbox.entries.count == 2)
        // A new object on the same store sees the same ledger.
        #expect(BaysylCoffeeLog(defaults: defaults, outbox: outbox).ledger.count == 2)
    }

    @Test("Diagnostic notes can never push a coffee note out of the outbox") func coffeeSurvivesFlood() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let outbox = BaysylNoteOutbox(defaults: defaults)
        outbox.enqueue(BaysylCoffee.noteText, at: Self.tapTime)
        for index in 0 ..< 30 {
            outbox.enqueue("Trio diagnostic: cpu exception \(index)", at: Self.tapTime.addingTimeInterval(Double(index + 1)))
        }
        outbox.enqueue(BaysylCoffee.noteText, at: Self.tapTime.addingTimeInterval(100))
        let notes = outbox.entries.map(\.note)
        #expect(notes.filter { $0 == BaysylCoffee.noteText }.count == 2)
        #expect(notes.count == BaysylNoteOutbox.limit + 2)
        // Oldest first is kept, and the diagnostics kept are the newest ones.
        #expect(notes.first == BaysylCoffee.noteText && notes.last == BaysylCoffee.noteText)
        #expect(notes[1] == "Trio diagnostic: cpu exception 18")

        // Coffee notes have their own, larger limit.
        for index in 0 ..< 60 {
            outbox.enqueue(BaysylCoffee.noteText, at: Self.tapTime.addingTimeInterval(200 + Double(index) * 30))
        }
        let after = outbox.entries
        #expect(after.filter { BaysylNoteOutbox.isKept($0.note) }.count == BaysylNoteOutbox.keptLimit)
        #expect(after.filter { !BaysylNoteOutbox.isKept($0.note) }.count == BaysylNoteOutbox.limit)
        #expect(after.last?.createdAt == Self.tapTime.addingTimeInterval(200 + 59 * 30))
        #expect(BaysylNoteOutbox.isKept("Coffee: with cream") && !BaysylNoteOutbox.isKept("Trio launch report: x"))
        #expect(BaysylNoteOutbox.trimmed([]).isEmpty)
    }

    @Test("Two coffees in the same second go out as two Notes with different times") func sameSecond() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let outbox = BaysylNoteOutbox(defaults: defaults)
        outbox.enqueue(BaysylCoffee.noteText, at: Self.tapTime)
        outbox.enqueue(BaysylCoffee.noteText, at: Self.tapTime.addingTimeInterval(0.4))
        let waiting = BaysylNoteOutbox.distinctTimes(outbox.entries)
        let treatments = waiting.map { BaseNightscoutManager.datedNoteTreatment(note: $0.note, createdAt: $0.createdAt) }
        let data = try JSONCoding.encoder.encode(treatments)
        let array = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let times = array.compactMap { $0["created_at"] as? String }
        // Nightscout merges treatments with the same type and created_at: the text of the two times must differ.
        #expect(times.count == 2 && Set(times).count == 2)
    }

    @Test("Retry: only with something waiting, and at most once in five minutes") func retryRule() {
        var retry = BaysylOutboxRetry()
        let start = Self.tapTime
        #expect(BaysylOutboxRetry.interval == 5 * 60)
        func ask(_ waiting: Int, _ seconds: TimeInterval) -> Bool {
            retry.shouldFlush(waiting: waiting, now: start.addingTimeInterval(seconds))
        }
        let empty = ask(0, 0)
        #expect(!empty)
        #expect(retry.lastAttempt == nil) // an empty outbox does not use up the interval
        let answers = [ask(1, 0), ask(1, 60), ask(3, 299), ask(1, 300), ask(0, 900)]
        #expect(answers == [true, false, false, true, false])
        // The clock set back does not block for good.
        let setBack = ask(1, -3600)
        #expect(setBack)
    }

    @Test("The outbox says how many notes wait and since when") func outboxWaiting() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BaysylNoteOutbox.waiting(in: defaults).count < 1)
        #expect(BaysylNoteOutbox.waiting(in: defaults).oldest == nil)
        let outbox = BaysylNoteOutbox(defaults: defaults)
        outbox.enqueue("b", at: Self.tapTime.addingTimeInterval(60))
        outbox.enqueue("a", at: Self.tapTime)
        #expect(BaysylNoteOutbox.waiting(in: defaults).count == 2)
        #expect(BaysylNoteOutbox.waiting(in: defaults).oldest == Self.tapTime)
    }

    @Test("The snapshot carries the coffee count and the outbox state, outside the fingerprint") func coffeeInSnapshot() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let calendar = Self.laCalendar
        let outbox = BaysylNoteOutbox(defaults: defaults)
        let log = BaysylCoffeeLog(defaults: defaults, outbox: outbox, calendar: calendar)
        func state(_ now: Date) -> BaysylAddOnState {
            BaysylAddOnState.current(defaults: defaults, safeMode: false)
                .withCoffeeState(defaults: defaults, now: now, calendar: calendar)
        }

        let before = state(Self.tapTime)
        #expect(before.coffeeTapsToday == 0 && before.coffeeTapsYesterday == 0 && before.coffeeLastTapAt == nil)
        #expect(before.noteOutboxCount == 0 && before.noteOutboxOldestAt == nil)

        log.tap(now: Self.tapTime)
        log.tap(now: Self.tapTime.addingTimeInterval(1800))
        let after = state(Self.tapTime.addingTimeInterval(1900))
        #expect(after.coffeeTapsToday == 2)
        #expect(after.coffeeLastTapAt == Self.tapTime.addingTimeInterval(1800))
        #expect(after.noteOutboxCount == 2 && after.noteOutboxOldestAt == Self.tapTime)

        // A tap, a new day or a flushed outbox never re-sends the profile.
        #expect(after != before)
        #expect(after.fingerprintForm == before.fingerprintForm)
        let form = after.fingerprintForm
        #expect(form.coffeeTapsToday == nil && form.coffeeTapsYesterday == nil && form.coffeeLastTapAt == nil)
        #expect(form.noteOutboxCount == nil && form.noteOutboxOldestAt == nil)

        let nextDay = state(Self.tapTime.addingTimeInterval(86400))
        #expect(nextDay.coffeeTapsToday == 0 && nextDay.coffeeTapsYesterday == 2)

        let json = try #require(
            JSONSerialization.jsonObject(with: try JSONCoding.encoder.encode(after)) as? [String: Any]
        )
        #expect(json["coffeeTapsToday"] as? Int == 2)
        #expect(json["coffeeTapsYesterday"] as? Int == 0)
        #expect(json["noteOutboxCount"] as? Int == 2)
        #expect((json["coffeeLastTapAt"] as? String)?.hasPrefix("2026-11-29T22:44:07") == true)
        #expect((json["noteOutboxOldestAt"] as? String)?.hasPrefix("2026-11-29T22:14:07") == true)
        #expect(try JSONCoding.decoder.decode(BaysylAddOnState.self, from: JSONCoding.encoder.encode(after)) == after)
        // The live state always carries the counts.
        #expect(BaysylAddOnState.current.coffeeTapsToday != nil && BaysylAddOnState.current.noteOutboxCount != nil)
    }

    @Test("The cyber cup is drawn inside its square, every part of it") func cyberCup() {
        let rect = CGRect(x: 10, y: 20, width: 32, height: 44)
        let square = CGRect(x: 10, y: 26, width: 32, height: 32)
        for part in BaysylCyberCupShape.Part.allCases {
            let bounds = BaysylCyberCupShape(part: part).path(in: rect).boundingRect
            #expect(!bounds.isEmpty || part == .steam, "\(part)")
            #expect(square.insetBy(dx: -0.01, dy: -0.01).contains(bounds), "\(part) leaves the square")
        }
        // The steam starts above the rim and each trace ends higher than it starts.
        let rim = BaysylCyberCupShape.mug[0].y
        for trace in BaysylCyberCupShape.traces {
            #expect(trace.allSatisfy { $0.y < rim })
            #expect((trace.last?.y ?? 1) < (trace.first?.y ?? 0))
        }
        #expect(BaysylCyberCupShape.traces.count == 2)
    }

    // MARK: - Coffee on the chart

    @Test("Chart markers: only taps in view, in time order, placed by their time") func chartMarksInWindow() {
        let start = Self.tapTime
        let end = start.addingTimeInterval(4 * 3600)
        let taps = [3.0, -0.5, 1, 4, 4.01, 0].map { start.addingTimeInterval($0 * 3600) } // out of order on purpose
        let marks = BaysylCoffeeMarks.marks(taps: taps, windowStart: start, windowEnd: end)
        #expect(marks.map(\.date) == [0.0, 1, 3, 4].map { start.addingTimeInterval($0 * 3600) })
        #expect(marks.map(\.fraction) == [0, 0.25, 0.75, 1])
        #expect(marks.allSatisfy { $0.count == 1 })
        #expect(BaysylCoffeeMarks.marks(taps: [], windowStart: start, windowEnd: end).isEmpty)
        #expect(BaysylCoffeeMarks.marks(taps: taps, windowStart: end, windowEnd: start).isEmpty)
        #expect(BaysylCoffeeMarks.marks(taps: taps, windowStart: start, windowEnd: start).isEmpty)
    }

    @Test("Chart markers: taps a few minutes apart are one marker with a count") func chartMarksCollapse() {
        let start = Self.tapTime
        let end = start.addingTimeInterval(3 * 3600)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        // 10, 12 and 14.9 min join the first; 15 min is 5 minutes after it and starts a new marker.
        let marks = BaysylCoffeeMarks.marks(taps: [at(10), at(12), at(14.9), at(15), at(90)], windowStart: start, windowEnd: end)
        #expect(marks.map(\.date) == [at(10), at(15), at(90)])
        #expect(marks.map(\.count) == [3, 1, 1])

        // Zoomed out, markers that would overlap on screen join too: 24 hours on a 390 pt chart is 14 pt per ~52 min.
        let wide = BaysylCoffeeMarks.collapseWithin(visibleSeconds: 24 * 3600, chartWidth: 390)
        #expect(abs(wide - 24 * 3600 * 14 / 390) < 0.001)
        let day = BaysylCoffeeMarks.marks(
            taps: [at(10), at(50), at(120)], windowStart: start, windowEnd: start.addingTimeInterval(24 * 3600),
            collapseWithin: wide
        )
        #expect(day.map(\.count) == [2, 1])
        // Zoomed in, never less than five minutes; nonsense sizes fall back to that.
        #expect(BaysylCoffeeMarks.collapseWithin(visibleSeconds: 3600, chartWidth: 390) == 5 * 60)
        #expect(BaysylCoffeeMarks.collapseWithin(visibleSeconds: 3600, chartWidth: 0) == 5 * 60)
    }

    @Test("Chart markers: the scrubbed marker and its chip") func chartMarkChip() {
        let start = Self.tapTime
        let marks = BaysylCoffeeMarks.marks(
            taps: [start, start.addingTimeInterval(60), start.addingTimeInterval(3600)],
            windowStart: start.addingTimeInterval(-600), windowEnd: start.addingTimeInterval(7200)
        )
        #expect(marks.count == 2)
        #expect(BaysylCoffeeMarks.chipText(marks[0], timeZone: Self.losAngeles) == "COFFEE x2 2:14 pm")
        #expect(BaysylCoffeeMarks.chipText(marks[1], timeZone: Self.losAngeles) == "COFFEE 3:14 pm")
        #expect(BaysylCoffeeMarks.mark(at: start.addingTimeInterval(100), in: marks, tolerance: 150) == marks[0])
        #expect(BaysylCoffeeMarks.mark(at: start.addingTimeInterval(3500), in: marks, tolerance: 150) == marks[1])
        #expect(BaysylCoffeeMarks.mark(at: start.addingTimeInterval(1800), in: marks, tolerance: 150) == nil)
        #expect(BaysylCoffeeMarks.mark(at: nil, in: marks, tolerance: 150) == nil)
    }

    @Test("A logged coffee raises the count the chart watches; a guarded tap does not") func chartSerial() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let log = BaysylCoffeeLog(defaults: defaults, outbox: BaysylNoteOutbox(defaults: defaults), calendar: Self.laCalendar)
        #expect(defaults.integer(forKey: BaysylCoffeeLog.serialKey) == 0)
        log.tap(now: Self.tapTime)
        log.tap(now: Self.tapTime.addingTimeInterval(3))
        #expect(defaults.integer(forKey: BaysylCoffeeLog.serialKey) == 1)
        log.tap(now: Self.tapTime.addingTimeInterval(30))
        #expect(defaults.integer(forKey: BaysylCoffeeLog.serialKey) == 2)
        #expect(BaysylCoffeeChartMarker.size >= 12 && BaysylCoffeeChartMarker.size <= 14)
    }
}
