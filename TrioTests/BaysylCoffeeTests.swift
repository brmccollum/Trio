import Foundation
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
        #expect(BaysylCoffee.repeatGuard == 60)
    }

    // MARK: - Double-tap guard

    @Test("A second tap within 60 seconds queues nothing; a later one does") func doubleTap() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let outbox = BaysylNoteOutbox(defaults: defaults)
        let log = BaysylCoffeeLog(defaults: defaults, outbox: outbox)
        let first = Self.tapTime

        #expect(log.lastLogged == nil)
        #expect(log.tap(now: first) == .logged(first))
        #expect(log.tap(now: first.addingTimeInterval(1)) == .alreadyLogged(first))
        #expect(log.tap(now: first.addingTimeInterval(59.9)) == .alreadyLogged(first))
        #expect(outbox.entries.count == 1)
        #expect(log.lastLogged == first)

        let second = first.addingTimeInterval(60)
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
            BaysylCoffee.decide(now: now, lastLogged: now.addingTimeInterval(-59)) ==
                .alreadyLogged(now.addingTimeInterval(-59))
        )
        #expect(BaysylCoffee.decide(now: now, lastLogged: now.addingTimeInterval(-60)) == .logged(now))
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
}
