import Foundation
import Testing

@testable import Trio

/// Tests for the "Baysyl quiet" notice: the age rule, the once-per-spell rule, the night hold, the wording,
/// and what is stored, reported and sent to the watch.
@Suite("Baysyl quiet notice tests") struct BaysylQuietTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private static let locale = Locale(identifier: "en_US")

    /// A local time on Sunday 2026-11-29 (or another day of that month).
    private static func at(_ hour: Int, _ minute: Int = 0, day: Int = 29) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let name = "BaysylQuietTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    private func brief(updated: Date?, alive: Date? = nil) -> BaysylBrief {
        BaysylBrief(updated: updated, headline: "h", items: [], test: nil, today: nil, alive: alive)
    }

    // MARK: - The brief's time

    @Test("The check-in is `alive` when the file has one, otherwise `updated`") func checkIn() throws {
        let json = #"{"v":1,"headline":"h","updated":"2026-11-29T05:10:00-08:00","alive":"2026-11-29T05:53:00-08:00"}"#
        let both = try BaysylBriefDecoder.decode(Data(json.utf8)).get()
        #expect(both.updated == Self.at(5, 10))
        #expect(both.alive == Self.at(5, 53))
        #expect(both.checkIn == Self.at(5, 53))

        let old = try BaysylBriefDecoder.decode(
            Data(#"{"v":1,"headline":"h","updated":"2026-11-29T05:10:00-08:00","alive":17}"#.utf8)
        ).get()
        #expect(old.alive == nil)
        #expect(old.checkIn == Self.at(5, 10))
        #expect(brief(updated: nil).checkIn == nil)

        // The stored form keeps it, and a brief stored before the field existed still decodes.
        let stored = try JSONEncoder().encode(both)
        #expect(try JSONDecoder().decode(BaysylBrief.self, from: stored) == both)
        let before = try JSONDecoder().decode(BaysylBrief.self, from: Data(#"{"headline":"h","items":[]}"#.utf8))
        #expect(before.alive == nil)
    }

    // MARK: - Age

    @Test("Quiet means the brief was over 60 minutes old when it was read") func quietSince() {
        let checkIn = Self.at(5, 53)
        #expect(BaysylQuiet.quietSince(checkIn: checkIn, readAt: Self.at(6, 53)) == nil)
        #expect(BaysylQuiet.quietSince(checkIn: checkIn, readAt: Self.at(6, 54)) == checkIn)
        #expect(BaysylQuiet.quietSince(checkIn: checkIn, readAt: Self.at(11, 36)) == checkIn)
        #expect(BaysylQuiet.quietSince(checkIn: checkIn, readAt: Self.at(5, 55)) == nil)
        // A check-in "after" the read (clock difference) is not quiet.
        #expect(BaysylQuiet.quietSince(checkIn: Self.at(7), readAt: Self.at(6)) == nil)
        // Setup states: nothing read, or a brief that gave no time.
        #expect(BaysylQuiet.quietSince(checkIn: nil, readAt: Self.at(12)) == nil)
        #expect(BaysylQuiet.quietSince(checkIn: checkIn, readAt: nil) == nil)
        #expect(BaysylQuiet.quietSince(checkIn: nil, readAt: nil) == nil)
    }

    @Test("Age in minutes: whole minutes, never negative, absent without a time") func ageMinutes() {
        #expect(BaysylQuiet.ageMinutes(checkIn: Self.at(5, 53), now: Self.at(11, 36)) == 343)
        #expect(BaysylQuiet.ageMinutes(checkIn: Self.at(5, 53), now: Self.at(5, 53).addingTimeInterval(59)) == 0)
        #expect(BaysylQuiet.ageMinutes(checkIn: Self.at(7), now: Self.at(6)) == 0)
        #expect(BaysylQuiet.ageMinutes(checkIn: nil, now: Self.at(6)) == nil)
    }

    @Test("Night is 11 pm up to 6 am local") func night() {
        #expect(!BaysylQuiet.isNight(Self.at(22, 59), calendar: Self.calendar))
        #expect(BaysylQuiet.isNight(Self.at(23, 0), calendar: Self.calendar))
        #expect(BaysylQuiet.isNight(Self.at(0, 0), calendar: Self.calendar))
        #expect(BaysylQuiet.isNight(Self.at(5, 59), calendar: Self.calendar))
        #expect(!BaysylQuiet.isNight(Self.at(6, 0), calendar: Self.calendar))
        #expect(!BaysylQuiet.isNight(Self.at(12, 0), calendar: Self.calendar))
    }

    // MARK: - Once per spell

    private func step(
        _ spell: inout BaysylQuietSpell,
        quietSince: Date?,
        now: Date,
        noticeOn: Bool = true,
        hasRead: Bool = true
    ) -> BaysylQuietSpell.Action {
        spell.step(noticeOn: noticeOn, hasRead: hasRead, quietSince: quietSince, now: now, calendar: Self.calendar)
    }

    @Test("One notification per quiet spell; a fresh brief ends the spell") func oncePerSpell() {
        var spell = BaysylQuietSpell()
        let since = Self.at(5, 53)
        #expect(step(&spell, quietSince: nil, now: Self.at(5, 55)) == .none)
        #expect(step(&spell, quietSince: since, now: Self.at(6, 54)) == .notify(since: since))
        // Every later check of the same spell: nothing.
        for minute in stride(from: 0, to: 300, by: 5) {
            #expect(step(&spell, quietSince: since, now: Self.at(7).addingTimeInterval(Double(minute) * 60)) == .none)
        }
        // A fresh brief: the notification is taken away, once.
        #expect(step(&spell, quietSince: nil, now: Self.at(11, 40)) == .withdraw)
        #expect(spell.notifiedFor == nil)
        #expect(step(&spell, quietSince: nil, now: Self.at(11, 45)) == .none)
        // Quiet again later: a new spell, a new notification.
        let later = Self.at(14, 0)
        #expect(step(&spell, quietSince: later, now: Self.at(15, 10)) == .notify(since: later))
        #expect(step(&spell, quietSince: later, now: Self.at(15, 15)) == .none)
    }

    @Test("A later check-in that is stale again is a new spell") func laterCheckIn() {
        var spell = BaysylQuietSpell()
        #expect(step(&spell, quietSince: Self.at(5, 53), now: Self.at(8)) == .notify(since: Self.at(5, 53)))
        #expect(step(&spell, quietSince: Self.at(12, 0), now: Self.at(16)) == .notify(since: Self.at(12, 0)))
        #expect(step(&spell, quietSince: Self.at(12, 0), now: Self.at(17)) == .none)
    }

    @Test("Setup states never notify: nothing read, brief or switch off") func setupStates() {
        var spell = BaysylQuietSpell()
        let since = Self.at(5, 53)
        #expect(step(&spell, quietSince: nil, now: Self.at(12), hasRead: false) == .none)
        // Not reachable through the store (no read means no quiet time), but the rule must hold by itself.
        #expect(step(&spell, quietSince: since, now: Self.at(12), hasRead: false) == .none)
        #expect(step(&spell, quietSince: since, now: Self.at(12), noticeOn: false) == .none)
        #expect(spell.notifiedFor == nil)
        // Turned on while still quiet: the one notification is sent then.
        #expect(step(&spell, quietSince: since, now: Self.at(12, 5)) == .notify(since: since))
        // Turned off afterwards: a fresh brief still takes the notification away.
        #expect(step(&spell, quietSince: nil, now: Self.at(12, 30), noticeOn: false) == .withdraw)
    }

    @Test("Never between 11 pm and 6 am: held until 6 am, dropped if a fresh brief comes first") func nightHold() {
        var spell = BaysylQuietSpell()
        let since = Self.at(22, 30, day: 28)
        #expect(step(&spell, quietSince: since, now: Self.at(23, 35, day: 28)) == .none)
        #expect(step(&spell, quietSince: since, now: Self.at(2, 0)) == .none)
        #expect(step(&spell, quietSince: since, now: Self.at(5, 59)) == .none)
        #expect(spell.notifiedFor == nil)
        #expect(step(&spell, quietSince: since, now: Self.at(6, 0)) == .notify(since: since))
        #expect(step(&spell, quietSince: since, now: Self.at(6, 5)) == .none)

        // The Mac came back during the night: nothing is ever sent, and there is nothing to withdraw.
        var other = BaysylQuietSpell()
        #expect(step(&other, quietSince: since, now: Self.at(1, 0)) == .none)
        #expect(step(&other, quietSince: nil, now: Self.at(3, 0)) == .none)
        #expect(step(&other, quietSince: nil, now: Self.at(6, 0)) == .none)

        // Quiet from the evening, first seen at 10:59 pm: sent at once, it is not night yet.
        var evening = BaysylQuietSpell()
        #expect(
            step(&evening, quietSince: Self.at(21, 0, day: 28), now: Self.at(22, 59, day: 28))
                == .notify(since: Self.at(21, 0, day: 28))
        )
    }

    // MARK: - Wording

    @Test("The line and the notification name the time, with the day when it was not today") func wording() {
        let since = Self.at(5, 53)
        let now = Self.at(11, 36)
        #expect(
            BaysylQuiet.line(since: since, now: now, calendar: Self.calendar, locale: Self.locale)
                == "Baysyl quiet since 5:53 am"
        )
        #expect(BaysylQuiet.notificationTitle == "Baysyl is quiet")
        #expect(
            BaysylQuiet.notificationBody(since: since, now: now, calendar: Self.calendar, locale: Self.locale)
                == "No check-in from the Mac since 5:53 am. Trio and your Dexcom alarms are not affected."
        )
        #expect(
            BaysylQuiet.line(since: Self.at(22, 30, day: 28), now: Self.at(6, 0), calendar: Self.calendar, locale: Self.locale)
                == "Baysyl quiet since Sat 10:30 pm"
        )
        #expect(
            BaysylQuiet.line(since: Self.at(5, 53, day: 20), now: now, calendar: Self.calendar, locale: Self.locale)
                == "Baysyl quiet since Nov 20, 5:53 am"
        )
    }

    // MARK: - Store

    @Test("The store keeps the check-in beside the brief and knows quiet only from a read") func store() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = BaysylBriefStore(defaults: defaults)
        #expect(store.lastGoodCheckIn == nil && store.quietSince == nil && store.quietNotifiedFor == nil)

        // A fresh brief, then hours pass with no further read (phone locked): still not "quiet".
        store.save(brief(updated: Self.at(5, 10), alive: Self.at(5, 53)), readAt: Self.at(5, 55))
        #expect(store.lastGoodCheckIn == Self.at(5, 53))
        #expect(store.quietSince == nil)

        // The same brief read again at 11:36 am: the Mac has been quiet since 5:53.
        store.save(brief(updated: Self.at(5, 10), alive: Self.at(5, 53)), readAt: Self.at(11, 36))
        #expect(store.quietSince == Self.at(5, 53))

        // A fresh one ends it.
        store.save(brief(updated: Self.at(11, 38)), readAt: Self.at(11, 40))
        #expect(store.lastGoodCheckIn == Self.at(11, 38))
        #expect(store.quietSince == nil)

        // A brief with no time at all: unknown, so not quiet, and the old time is not kept.
        store.save(brief(updated: nil), readAt: Self.at(18, 0))
        #expect(store.lastGoodCheckIn == nil && store.quietSince == nil)

        store.quietNotifiedFor = Self.at(5, 53)
        #expect(store.quietNotifiedFor == Self.at(5, 53))
        store.quietNotifiedFor = nil
        #expect(defaults.object(forKey: BaysylBriefStore.quietNotifiedForKey) == nil)
    }

    // MARK: - Reporting

    @Test("quietNotice is reported: on by default with the brief, off without it and in safe mode") func reported() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).quietNotice == false)
        defaults.set(true, forKey: BaysylAddOns.briefKey)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).quietNotice == true)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: true).quietNotice == false)
        defaults.set(false, forKey: BaysylAddOns.quietNoticeKey)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).quietNotice == false)
        #expect(BaysylAddOnState.reportedDefaults[BaysylAddOns.quietNoticeKey] == true)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).reportLine.contains("quiet notice off"))
    }

    @Test("briefAgeMinutes is reported and does not count towards the settings fingerprint") func ageReported() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: BaysylAddOns.briefKey)
        func state(now: Date, safeMode: Bool = false) -> BaysylAddOnState {
            BaysylAddOnState.current(defaults: defaults, safeMode: safeMode).withBriefState(defaults: defaults, now: now)
        }
        func snapshot(_ state: BaysylAddOnState) -> NightscoutTrioSettingsSnapshot {
            NightscoutTrioSettingsSnapshot(
                preferences: Preferences(),
                pumpSettings: PumpSettings(insulinActionCurve: 7, maxBolus: 6, maxBasal: 3.5),
                appSettings: TrioSettings(),
                appVersion: "1.0.2",
                branchAndSha: "branch abc1234",
                baysyl: state
            )
        }
        let store = BaysylBriefStore(defaults: defaults)
        // No folder, nothing read: absent.
        #expect(state(now: Self.at(12)).briefAgeMinutes == nil)

        store.setFolder(bookmark: Data([1]), name: "Baysyl")
        #expect(state(now: Self.at(12)).briefAgeMinutes == nil)
        store.save(brief(updated: Self.at(5, 53)), readAt: Self.at(5, 55))
        #expect(state(now: Self.at(6, 0)).briefAgeMinutes == 7)
        #expect(state(now: Self.at(11, 36)).briefAgeMinutes == 343)
        #expect(state(now: Self.at(11, 36), safeMode: true).briefAgeMinutes == nil)

        // The age grows by itself: it must not re-send the profile.
        #expect(snapshot(state(now: Self.at(6, 0))).fingerprint == snapshot(state(now: Self.at(11, 36))).fingerprint)
        #expect(state(now: Self.at(11, 36)).fingerprintForm.briefAgeMinutes == nil)

        let data = try JSONCoding.encoder.encode(snapshot(state(now: Self.at(11, 36))))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let baysyl = try #require(json["baysyl"] as? [String: Any])
        #expect(baysyl["briefAgeMinutes"] as? Int == 343)
        #expect(baysyl["quietNotice"] as? Bool == true)

        // The switch itself does count.
        let on = snapshot(state(now: Self.at(6, 0))).fingerprint
        defaults.set(false, forKey: BaysylAddOns.quietNoticeKey)
        #expect(snapshot(state(now: Self.at(6, 0))).fingerprint != on)
    }

    // MARK: - Watch

    @Test("The watch payload carries the quiet time only while quiet") func watchPayload() {
        let plain = BaysylWatchBrief(brief(updated: Self.at(5, 53)))
        #expect(plain.quietSince == nil)
        #expect(plain.dictionary[WatchMessageKeys.baysylBriefQuietSince] == nil)

        let quiet = BaysylWatchBrief(brief(updated: Self.at(5, 53)), quietSince: Self.at(5, 53))
        #expect(
            quiet.dictionary[WatchMessageKeys.baysylBriefQuietSince] as? TimeInterval
                == Self.at(5, 53).timeIntervalSince1970
        )
        #expect(quiet != plain)
        #expect(PropertyListSerialization.propertyList(quiet.dictionary, isValidFor: .binary))
    }
}
