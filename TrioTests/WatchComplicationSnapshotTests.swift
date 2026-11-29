import Foundation
import Testing

@testable import Trio

/// The watch-face complication is display only. These pin down its one safety rule (a reading 15 minutes
/// old or older is never drawn as a number), the write/reload throttle and the timeline plan.
@Suite("Watch complication snapshot tests") struct WatchComplicationSnapshotTests {
    private let reading = Date(timeIntervalSince1970: 1_795_000_000)

    private func snapshot(
        glucose: String = "112",
        trend: String? = "Flat",
        delta: String = "+2",
        offworld: Bool = false,
        at date: Date? = nil
    ) -> WatchComplicationSnapshot {
        WatchComplicationSnapshot(
            glucose: glucose, trend: trend, delta: delta, units: "mg/dL",
            readingDate: date ?? reading, offworld: offworld
        )
    }

    private func display(minutesOld: Double, _ snap: WatchComplicationSnapshot? = nil) -> WatchComplicationDisplay {
        WatchComplicationDisplay(snapshot: snap ?? snapshot(), at: reading.addingTimeInterval(minutesOld * 60))
    }

    // MARK: Stale rule

    @Test("A fresh reading shows number, arrow, change and age") func fresh() {
        let shown = display(minutesOld: 4)
        #expect(shown.hasData && !shown.isStale)
        #expect(shown.glucose == "112")
        #expect(shown.arrow == "→")
        #expect(shown.delta == "+2")
        #expect(shown.age == "4m")
        #expect(shown.line == "112 → +2 · 4m")
        #expect(shown.detail == "→ +2 · 4m")
    }

    @Test("Just under 15 minutes is still a number; 15 minutes and older is dashes plus the age") func staleBoundary() {
        let justFresh = display(minutesOld: 14.99)
        #expect(!justFresh.isStale)
        #expect(justFresh.glucose == "112")

        let staleAges: [Double] = [15, 15.01, 17, 59, 120, 4320]
        for minutes in staleAges {
            let shown = display(minutesOld: minutes)
            #expect(shown.isStale, "\(minutes) min")
            #expect(shown.glucose == "--", "\(minutes) min")
            #expect(shown.arrow.isEmpty && shown.delta.isEmpty, "\(minutes) min")
            #expect(!shown.line.contains("112"), "\(minutes) min")
            #expect(!shown.detail.contains("112"), "\(minutes) min")
            #expect(!shown.age.isEmpty, "\(minutes) min")
        }
        #expect(display(minutesOld: 17).line == "-- · 17m old")
        #expect(display(minutesOld: 17).detail == "17m old")
    }

    @Test("Age text: minutes, hours, days; a reading from the future counts as now") func ageText() {
        #expect(WatchComplicationDisplay.ageText(seconds: 0) == "now")
        #expect(WatchComplicationDisplay.ageText(seconds: 59) == "now")
        #expect(WatchComplicationDisplay.ageText(seconds: 60) == "1m")
        #expect(WatchComplicationDisplay.ageText(seconds: 59 * 60) == "59m")
        #expect(WatchComplicationDisplay.ageText(seconds: 60 * 60) == "1h")
        #expect(WatchComplicationDisplay.ageText(seconds: 47 * 3600) == "47h")
        #expect(WatchComplicationDisplay.ageText(seconds: 48 * 3600) == "2d")
        #expect(WatchComplicationDisplay.ageText(seconds: -30) == "now")
    }

    @Test("A reading dated a little ahead is accepted, far ahead is not trusted") func futureReadings() {
        #expect(!display(minutesOld: -4).isStale)
        let far = display(minutesOld: -6)
        #expect(far.isStale)
        #expect(far.glucose == "--")
    }

    @Test("Nothing stored: no data, dashes, no arrow") func empty() {
        let shown = WatchComplicationDisplay(snapshot: nil, at: reading)
        #expect(!shown.hasData)
        #expect(shown.glucose == "--")
        #expect(shown.arrow.isEmpty && shown.age.isEmpty && shown.detail.isEmpty)
        #expect(shown.line == "Trio --")
    }

    @Test("Trend arrows; an unknown trend draws none") func arrows() {
        #expect(WatchComplicationDisplay.arrow(for: "SingleUp") == "↑")
        #expect(WatchComplicationDisplay.arrow(for: "FortyFiveUp") == "↗")
        #expect(WatchComplicationDisplay.arrow(for: "Flat") == "→")
        #expect(WatchComplicationDisplay.arrow(for: "FortyFiveDown") == "↘")
        #expect(WatchComplicationDisplay.arrow(for: "SingleDown") == "↓")
        #expect(WatchComplicationDisplay.arrow(for: "DoubleUp") == "⇈")
        #expect(WatchComplicationDisplay.arrow(for: "DoubleDown") == "⇊")
        #expect(WatchComplicationDisplay.arrow(for: "NotComputable").isEmpty)
        #expect(WatchComplicationDisplay.arrow(for: nil).isEmpty)
        #expect(display(minutesOld: 2, snapshot(trend: nil)).line == "112 +2 · 2m")
    }

    // MARK: Building a snapshot

    @Test("No snapshot without a usable reading") func make() {
        func made(_ glucose: String?, _ date: Date?) -> WatchComplicationSnapshot? {
            WatchComplicationSnapshot.make(
                glucose: glucose, trend: "", delta: "--", units: nil, readingDate: date, offworld: true
            )
        }
        #expect(made(nil, reading) == nil)
        #expect(made("", reading) == nil)
        #expect(made("  ", reading) == nil)
        #expect(made("--", reading) == nil)
        #expect(made("112", nil) == nil)
        let good = made(" 112 ", reading)
        #expect(good?.glucose == "112")
        #expect(good?.trend == nil)
        #expect(good?.delta == "")
        #expect(good?.units == "mg/dL")
        #expect(good?.offworld == true)
    }

    @Test("The phone's watch state gives the newest reading's time, not the send time") func fromWatchState() {
        var state = WatchState(date: reading.addingTimeInterval(500))
        #expect(state.complicationSnapshot == nil)
        state.currentGlucose = "112"
        state.trend = "Flat"
        state.delta = "+2"
        #expect(state.complicationSnapshot == nil) // no reading time yet
        state.glucoseValues = [
            (date: reading.addingTimeInterval(-300), glucose: 110, color: "#fff"),
            (date: reading, glucose: 112, color: "#fff")
        ].map { WatchGlucoseObject(date: $0.date, glucose: $0.glucose, color: $0.color) }
        let made = state.complicationSnapshot
        #expect(made?.readingDate == reading)
        #expect(made?.glucose == "112")
        #expect(made?.units == state.units.rawValue)
    }

    // MARK: Storage and throttle

    @Test("Encode and decode; another version or junk is ignored") func coding() throws {
        let snap = snapshot()
        #expect(WatchComplicationStore.decode(WatchComplicationStore.encode(snap)) == snap)
        var other = snap
        other.version = WatchComplicationSnapshot.currentVersion + 1
        #expect(WatchComplicationStore.decode(WatchComplicationStore.encode(other)) == nil)
        #expect(WatchComplicationStore.decode(Data("junk".utf8)) == nil)
        #expect(WatchComplicationStore.decode(nil) == nil)
    }

    @Test("One write per new reading: the same reading again is not published") func throttle() throws {
        let name = "WatchComplicationSnapshotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(WatchComplicationStore.read(from: defaults) == nil)
        #expect(WatchComplicationStore.publish(snapshot(), to: defaults))
        // the same reading, by the same route and by the other one (timestamp a rounding step away)
        #expect(!WatchComplicationStore.publish(snapshot(), to: defaults))
        #expect(!WatchComplicationStore.publish(snapshot(at: reading.addingTimeInterval(0.0004)), to: defaults))
        #expect(!WatchComplicationStore.publish(snapshot(at: reading.addingTimeInterval(-0.0004)), to: defaults))
        // an older reading never replaces a newer one
        #expect(!WatchComplicationStore.publish(snapshot(glucose: "90", at: reading.addingTimeInterval(-300)), to: defaults))
        #expect(WatchComplicationStore.read(from: defaults)?.glucose == "112")
        // the same reading with something visible changed (the theme) is published once
        #expect(WatchComplicationStore.publish(snapshot(offworld: true), to: defaults))
        #expect(!WatchComplicationStore.publish(snapshot(offworld: true), to: defaults))
        // a newer reading is published
        #expect(WatchComplicationStore.publish(snapshot(glucose: "118", at: reading.addingTimeInterval(300)), to: defaults))
        #expect(WatchComplicationStore.read(from: defaults)?.glucose == "118")
        // clearing reports whether there was anything to clear
        #expect(WatchComplicationStore.clear(defaults))
        #expect(!WatchComplicationStore.clear(defaults))
        #expect(WatchComplicationStore.read(from: defaults) == nil)
    }

    @Test("The phone transfers once per new reading") func transferThrottle() {
        #expect(WatchComplicationTransferThrottle.allows(readingDate: reading, lastSent: nil))
        #expect(!WatchComplicationTransferThrottle.allows(readingDate: reading, lastSent: reading))
        #expect(!WatchComplicationTransferThrottle.allows(readingDate: reading.addingTimeInterval(-300), lastSent: reading))
        #expect(WatchComplicationTransferThrottle.allows(readingDate: reading.addingTimeInterval(300), lastSent: reading))
    }

    @Test("An unexpanded or missing app group name gives no store") func suiteName() {
        // The test bundle has no AppGroupID entry.
        #expect(WatchComplicationStore.suiteName(bundle: Bundle(for: BundleMarker.self)) == nil)
        #expect(WatchComplicationStore.sharedDefaults(bundle: Bundle(for: BundleMarker.self)) == nil)
    }

    // MARK: Timeline

    @Test("The timeline turns the number into dashes at 15 minutes with no word from the app") func timeline() {
        let now = reading.addingTimeInterval(4 * 60 + 20)
        let dates = WatchComplicationTimeline.dates(readingDate: reading, now: now)
        #expect(dates.first == now)
        #expect(dates == dates.sorted())
        #expect(Set(dates).count == dates.count)
        #expect(dates.contains(reading.addingTimeInterval(15 * 60)))
        #expect(dates.count <= 30)

        // every entry before the 15-minute mark is a number; every entry from it on is dashes
        for date in dates {
            let shown = WatchComplicationDisplay(snapshot: snapshot(), at: date)
            #expect(shown.isStale == (date >= reading.addingTimeInterval(15 * 60)))
        }
        // the last planned entry is 12 hours after the reading, and the reload comes after it
        #expect(dates.last == reading.addingTimeInterval(12 * 3600))
        let reload = WatchComplicationTimeline.reloadDate(afterLastEntry: dates.last ?? now, now: now)
        #expect(reload > (dates.last ?? now))
    }

    @Test("No reading, or a reading already very old: one entry now, and a reload later") func timelineWithoutReading() {
        let now = reading
        #expect(WatchComplicationTimeline.dates(readingDate: nil, now: now) == [now])
        #expect(WatchComplicationTimeline.dates(readingDate: now.addingTimeInterval(3600), now: now) == [now])
        #expect(WatchComplicationTimeline.dates(readingDate: now.addingTimeInterval(-13 * 3600), now: now) == [now])
        let reload = WatchComplicationTimeline.reloadDate(afterLastEntry: now.addingTimeInterval(-60), now: now)
        #expect(reload == now.addingTimeInterval(WatchComplicationTimeline.recheckInterval))
    }

    private final class BundleMarker {}
}
