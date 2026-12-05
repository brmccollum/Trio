import Foundation
import Testing

@testable import Trio

/// Tests for "Sleep on chart": the label of a night, a nap and a period with time in bed only, clipping to the
/// visible time range and to `now`, overlapping periods, and the rules of the read (never before the launch
/// finished, never in safe mode or with a switch off, never without Health access, never more often than
/// every 5 minutes unless forced).
@Suite("Sleep markers tests") struct SleepMarkersTests {
    private static let base = Date(timeIntervalSince1970: 1_795_990_000)
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    private func at(_ minutes: Double) -> Date { Self.base.addingTimeInterval(minutes * 60) }

    private func period(
        from start: Double,
        to end: Double,
        asleep: Int,
        source: HealthShareSleepPeriod.Source = .asleep
    ) -> HealthShareSleepPeriod {
        HealthShareSleepPeriod(start: at(start), end: at(end), asleepMinutes: asleep, source: source)
    }

    private func sample(_ stage: HealthShareSleepStage, from start: Double, to end: Double) -> HealthShareSleepSample {
        HealthShareSleepSample(start: at(start), end: at(end), stage: stage)
    }

    // MARK: - Text

    @Test("Durations read as hours and minutes") func durations() {
        #expect(SleepMarkers.durationText(minutes: 0) == "0 min")
        #expect(SleepMarkers.durationText(minutes: 48) == "48 min")
        #expect(SleepMarkers.durationText(minutes: 60) == "1 h")
        #expect(SleepMarkers.durationText(minutes: 76) == "1 h 16 min")
        #expect(SleepMarkers.durationText(minutes: 321) == "5 h 21 min")
        #expect(SleepMarkers.durationText(minutes: -5) == "0 min")
    }

    @Test("Three hours asleep is sleep, under three hours is a nap, no asleep stage is time in bed") func labels() {
        let now = at(2000)
        let items = SleepMarkers.items(
            from: [
                period(from: 0, to: 340, asleep: 321),
                period(from: 600, to: 680, asleep: 76),
                period(from: 900, to: 1262, asleep: 362, source: .inBed),
                period(from: 1500, to: 1700, asleep: 180),
                period(from: 1800, to: 1990, asleep: 179)
            ],
            now: now
        )
        #expect(items.map(\.kind) == [.sleep, .nap, .inBed, .sleep, .nap])
        #expect(items.map(SleepMarkers.label) == [
            "Sleep 5 h 21 min", "Nap 1 h 16 min", "In bed 6 h 2 min", "Sleep 3 h", "Nap 2 h 59 min"
        ])
        // A short time in bed is still "In bed", never a nap.
        #expect(SleepMarkers.kind(source: .inBed, minutes: 20) == .inBed)
    }

    @Test("The chip carries the label and the times of the whole period") func detail() {
        // 1_795_990_000 is 2026-11-29 22:06:40 UTC.
        let item = SleepMarkers.Item(start: at(0), end: at(340), minutes: 321, kind: .sleep)
        #expect(SleepMarkers.timeText(at(0), timeZone: Self.utc) == "10:06 pm")
        #expect(SleepMarkers.detail(item, timeZone: Self.utc) == "Sleep 5 h 21 min \u{00B7} 10:06 pm-3:46 am")
    }

    // MARK: - Items

    @Test("No periods: no items and no bands") func empty() {
        #expect(SleepMarkers.items(from: [], now: at(0)).isEmpty)
        #expect(SleepMarkers.bands([], windowStart: at(0), windowEnd: at(60)).isEmpty)
        #expect(SleepMarkers.bands(from: [], windowStart: at(0), windowEnd: at(60), now: at(60)).isEmpty)
        #expect(SleepMarkers.item(at: at(0), in: []) == nil)
    }

    @Test("A period ending after now is cut at now; one that has not begun is left out") func afterNow() {
        let now = at(100)
        let items = SleepMarkers.items(
            from: [
                // In progress as far as the samples say, but stamped past now: cut at now, minutes capped.
                period(from: 40, to: 400, asleep: 340),
                // Entirely in the future, and one with no length.
                period(from: 100, to: 300, asleep: 200),
                period(from: 20, to: 20, asleep: 0)
            ],
            now: now
        )
        #expect(items.count == 1)
        #expect(items.first?.start == at(40))
        #expect(items.first?.end == now)
        #expect(items.first?.minutes == 60)
        #expect(items.first?.kind == .nap)

        // The band never runs past now either, whatever the window.
        let bands = SleepMarkers.bands(
            from: [period(from: 40, to: 400, asleep: 340)], windowStart: at(0), windowEnd: at(200), now: now
        )
        #expect(bands.count == 1)
        #expect(bands.first?.end == now)
        #expect(bands.first?.endFraction == 0.5)
        #expect(bands.first?.endsAfter == false)
    }

    @Test("Overlapping periods count once: asleep before in bed, then the longer one") func overlapping() {
        let now = at(3000)
        // The same night from two sources: one with stages, one with time in bed only (longer).
        let night = SleepMarkers.items(
            from: [
                period(from: 0, to: 480, asleep: 480, source: .inBed),
                period(from: 20, to: 440, asleep: 400)
            ],
            now: now
        )
        #expect(night.count == 1)
        #expect(night.first?.kind == .sleep)
        #expect(night.first?.minutes == 400)

        // Two asleep periods that overlap: the one with more minutes is kept.
        let two = SleepMarkers.items(
            from: [period(from: 1000, to: 1100, asleep: 90), period(from: 1050, to: 1500, asleep: 420)],
            now: now
        )
        #expect(two.map(\.minutes) == [420])

        // Periods that only touch are both kept, oldest first, whatever the order they arrive in.
        let apart = SleepMarkers.items(
            from: [period(from: 2100, to: 2200, asleep: 95), period(from: 2000, to: 2100, asleep: 100)],
            now: now
        )
        #expect(apart.map(\.start) == [at(2000), at(2100)])

        // The same input gives the same output.
        let input = [period(from: 0, to: 100, asleep: 90), period(from: 50, to: 150, asleep: 90)]
        #expect(SleepMarkers.items(from: input, now: now) == SleepMarkers.items(from: input.reversed(), now: now))
        #expect(SleepMarkers.items(from: input, now: now).map(\.start) == [at(0)])
    }

    @Test("The period under a time is found, edges included") func itemAt() {
        let items = SleepMarkers.items(
            from: [period(from: 0, to: 100, asleep: 100), period(from: 300, to: 700, asleep: 380)], now: at(1000)
        )
        #expect(SleepMarkers.item(at: at(0), in: items)?.start == at(0))
        #expect(SleepMarkers.item(at: at(100), in: items)?.start == at(0))
        #expect(SleepMarkers.item(at: at(200), in: items) == nil)
        #expect(SleepMarkers.item(at: at(500), in: items)?.start == at(300))
    }

    // MARK: - Bands

    @Test("Bands are clipped at both window edges and keep the whole period's label") func clipping() {
        let items = SleepMarkers.items(
            from: [
                period(from: -200, to: 100, asleep: 290),
                period(from: 400, to: 480, asleep: 70),
                period(from: 900, to: 1400, asleep: 480),
                period(from: -600, to: -300, asleep: 290),
                period(from: 1000 + 300, to: 1000 + 600, asleep: 290)
            ],
            now: at(5000)
        )
        // The last two: one over before the window, one overlapping the third (dropped as the shorter).
        let bands = SleepMarkers.bands(items, windowStart: at(0), windowEnd: at(1000))
        #expect(bands.count == 3)

        #expect(bands[0].startsBefore && !bands[0].endsAfter)
        #expect(bands[0].start == at(0) && bands[0].end == at(100))
        #expect(bands[0].startFraction == 0 && bands[0].endFraction == 0.1)
        #expect(bands[0].label == "Sleep 4 h 50 min")
        #expect(bands[0].minutes == 290)

        #expect(!bands[1].startsBefore && !bands[1].endsAfter)
        #expect(bands[1].startFraction == 0.4 && bands[1].endFraction == 0.48)
        #expect(bands[1].label == "Nap 1 h 10 min")

        #expect(!bands[2].startsBefore && bands[2].endsAfter)
        #expect(bands[2].start == at(900) && bands[2].end == at(1000))
        #expect(bands[2].startFraction == 0.9 && bands[2].endFraction == 1)
        #expect(bands[2].label == "Sleep 8 h")
        #expect(abs(bands[2].midFraction - 0.95) < 1e-9)

        // A period that covers the whole window.
        let whole = SleepMarkers.bands(items, windowStart: at(950), windowEnd: at(1000))
        #expect(whole.count == 1)
        #expect(whole[0].startsBefore && whole[0].endsAfter)
        #expect(whole[0].startFraction == 0 && whole[0].endFraction == 1)

        // A period that only touches an edge is not in view; a window with no length has no bands.
        #expect(SleepMarkers.bands(items, windowStart: at(100), windowEnd: at(400)).isEmpty)
        #expect(SleepMarkers.bands(items, windowStart: at(500), windowEnd: at(500)).isEmpty)
        #expect(SleepMarkers.bands(items, windowStart: at(500), windowEnd: at(400)).isEmpty)
    }

    @Test("The chip is centred on the part in view and kept inside the chart") func chipCenter() {
        let items = SleepMarkers.items(
            from: [period(from: -200, to: 20, asleep: 200), period(from: 400, to: 600, asleep: 190)], now: at(5000)
        )
        let bands = SleepMarkers.bands(items, windowStart: at(0), windowEnd: at(1000))
        #expect(bands.count == 2)
        // Mid 0.01 of 400 points is 4: held at half the width plus the edge.
        #expect(SleepMarkers.chipCenter(bands[0], width: 200, chartWidth: 400) == 104)
        #expect(SleepMarkers.chipCenter(bands[1], width: 200, chartWidth: 400) == 200)
        // A chip wider than the chart still gets one place.
        #expect(SleepMarkers.chipCenter(bands[1], width: 500, chartWidth: 400) == 254)
    }

    @Test("Raw samples: stages collapse into one night, a night in progress ends at its last sample") func fromSamples() {
        // In bed 0-420 with stages 10-200 and 210-300 so far; now is 305. A nap earlier, far enough apart.
        let samples = [
            sample(.asleep, from: -400, to: -340),
            sample(.inBed, from: 0, to: 420),
            sample(.asleep, from: 10, to: 200),
            sample(.awake, from: 200, to: 210),
            sample(.asleep, from: 210, to: 300)
        ]
        let now = at(305)
        let items = SleepMarkers.items(from: HealthShareCollapser.sleepPeriods(from: samples), now: now)
        #expect(items.count == 2)
        #expect(SleepMarkers.label(items[0]) == "Nap 1 h")
        // The night runs to its last asleep sample, not to now and not to the end of the in-bed sample.
        #expect(items[1].start == at(10) && items[1].end == at(300))
        #expect(SleepMarkers.label(items[1]) == "Sleep 4 h 40 min")
    }

    // MARK: - The read

    private final class FakeReader: SleepMarkerReading, @unchecked Sendable {
        var accessRequested = true
        var result: [HealthShareSleepSample] = []
        var fails = false
        var onRead: () -> Void = {}
        private(set) var reads: [(from: Date, to: Date)] = []
        private(set) var accessQuestions = 0

        func sleepAccessWasRequested() async -> Bool {
            accessQuestions += 1
            return accessRequested
        }

        func sleepSamples(from: Date, to: Date) async throws -> [HealthShareSleepSample] {
            reads.append((from, to))
            onRead()
            if fails { throw CocoaError(.fileReadUnknown) }
            return result
        }
    }

    private final class Flags: @unchecked Sendable {
        var isOn = true
        var launchFinished = true
        var appReady = true
        var published: [[SleepMarkers.Item]] = []
    }

    private func service(_ reader: FakeReader, _ flags: Flags) -> SleepMarkerService {
        SleepMarkerService(
            reader: reader,
            isOn: { flags.isOn },
            isLaunchFinished: { flags.launchFinished },
            isAppReady: { flags.appReady },
            publish: { flags.published.append($0) }
        )
    }

    @Test("Nothing is asked of Health before the launch has finished") func waitsForLaunch() async {
        let reader = FakeReader()
        let flags = Flags()
        flags.launchFinished = false
        let outcome = await service(reader, flags).refresh(now: at(0), force: true)
        #expect(outcome == .launching)
        #expect(reader.reads.isEmpty && reader.accessQuestions == 0)
        #expect(flags.published.isEmpty)
    }

    @Test("A switch off or safe mode: Health is not touched and the chart is cleared") func off() async {
        let reader = FakeReader()
        let flags = Flags()
        flags.isOn = false
        let outcome = await service(reader, flags).refresh(now: at(0), force: true)
        #expect(outcome == .off)
        #expect(reader.reads.isEmpty && reader.accessQuestions == 0)
        #expect(flags.published == [[]])
    }

    @Test("Locked or in the background: nothing is read and what is shown stays") func notReady() async {
        let reader = FakeReader()
        let flags = Flags()
        flags.appReady = false
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .notReady)
        #expect(reader.reads.isEmpty && reader.accessQuestions == 0)
        #expect(flags.published.isEmpty)
    }

    @Test("Health never asked for sleep: nothing is read, nothing is shown") func noAccess() async {
        let reader = FakeReader()
        reader.accessRequested = false
        let flags = Flags()
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .noAccess)
        #expect(reader.reads.isEmpty)
        #expect(flags.published == [[]])
    }

    @Test("A read covers the chart's history plus the look-behind and publishes the collapsed periods") func loads() async {
        let reader = FakeReader()
        let now = at(0)
        reader.result = [
            sample(.asleep, from: -600, to: -300),
            sample(.asleep, from: -295, to: -180),
            sample(.asleep, from: -100, to: -50),
            // Over before the chart's history began (only inside the look-behind): read, not shown.
            sample(.asleep, from: -72 * 60 - 500, to: -72 * 60 - 100)
        ]
        let flags = Flags()
        let outcome = await service(reader, flags).refresh(now: now)
        #expect(outcome == .loaded(2))
        #expect(reader.reads.count == 1)
        #expect(reader.reads.first?.to == now)
        #expect(reader.reads.first?.from == now.addingTimeInterval(-(72 + 12) * 3600))
        #expect(flags.published.count == 1)
        #expect(flags.published.first?.map(SleepMarkers.label) == ["Sleep 6 h 55 min", "Nap 50 min"])
    }

    @Test("A night that straddles the start of the history is shown whole") func straddles() async {
        let reader = FakeReader()
        let edge = -72.0 * 60
        reader.result = [sample(.asleep, from: edge - 300, to: edge + 120)]
        let flags = Flags()
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .loaded(1))
        #expect(flags.published.first?.first?.start == at(edge - 300))
        #expect(flags.published.first?.map(SleepMarkers.label) == ["Sleep 7 h"])
    }

    @Test("Reads are at most 5 minutes apart unless forced, the same pace as workouts") func throttled() async {
        #expect(SleepMarkerService.minimumInterval == WorkoutMarkerService.minimumInterval)
        #expect(SleepMarkerService.window == WorkoutMarkerService.window)
        let reader = FakeReader()
        let flags = Flags()
        let service = service(reader, flags)
        #expect(await service.refresh(now: at(0)) == .loaded(0))
        #expect(await service.refresh(now: at(4.9)) == .throttled)
        #expect(reader.reads.count == 1)
        #expect(await service.refresh(now: at(4.9), force: true) == .loaded(0))
        #expect(await service.refresh(now: at(10)) == .loaded(0))
        #expect(reader.reads.count == 3)
        // A clock that went backwards does not block reads.
        #expect(await service.refresh(now: at(-60)) == .loaded(0))
    }

    @Test("A failed read leaves the chart as it was") func failed() async {
        let reader = FakeReader()
        reader.result = [sample(.asleep, from: -500, to: -100)]
        let flags = Flags()
        let service = service(reader, flags)
        #expect(await service.refresh(now: at(0)) == .loaded(1))
        reader.fails = true
        #expect(await service.refresh(now: at(10)) == .failed)
        #expect(flags.published.count == 1)
    }

    @Test("A switch turned off while Health was being read: nothing is shown") func turnedOffMidRead() async {
        let reader = FakeReader()
        reader.result = [sample(.asleep, from: -500, to: -100)]
        let flags = Flags()
        reader.onRead = { flags.isOn = false }
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .off)
        #expect(flags.published == [[]])
    }

    // MARK: - The switch

    @Test("The switch is stored under its own key, starts on, and is off in safe mode") func switchKey() throws {
        let name = "SleepMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = BaysylAddOns.sleepMarkersKey
        #expect(key == "bryan.addons.sleepMarkers")
        #expect(BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: false))
        #expect(!BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: true))
        defaults.set(false, forKey: key)
        #expect(!BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: false))
        #expect(BaysylAddOnState.reportedDefaults[key] == true)
    }
}
