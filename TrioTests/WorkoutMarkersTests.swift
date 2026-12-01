import Foundation
import HealthKit
import Testing

@testable import Trio

/// Tests for "Workouts on the chart": the kind and label of a workout, de-duplication of a workout recorded by
/// two devices, clipping to the visible time range, chip placement, and the rules of the read (never before
/// the launch finished, never in safe mode or with the switch off, never without Health access).
@Suite("Workout markers tests") struct WorkoutMarkersTests {
    private static let base = Date(timeIntervalSince1970: 1_795_990_000)

    private func at(_ minutes: Double) -> Date { Self.base.addingTimeInterval(minutes * 60) }

    private func item(
        _ kind: WorkoutMarkers.Kind,
        from start: Double,
        minutes: Double,
        km: Double? = nil,
        heart: Double? = nil
    ) -> WorkoutMarkers.Item {
        WorkoutMarkers.Item(
            id: UUID(), kind: kind, start: at(start), end: at(start + minutes), distanceKm: km, averageHeartRate: heart
        )
    }

    private func workout(
        _ type: String,
        from start: Double,
        minutes: Double,
        km: Double? = nil,
        heart: Double? = nil
    ) -> HealthShareWorkout {
        HealthShareWorkout(
            uuid: UUID(), typeName: type, start: at(start), end: at(start + minutes), distanceKm: km,
            activeKcal: nil, averageHeartRate: heart, maximumHeartRate: nil
        )
    }

    // MARK: - Kind and text

    @Test("Health type names map to the short words") func kinds() {
        let expected: [String: String] = [
            "Running": "RUN", "Walking": "WALK", "Hiking": "HIKE", "PaddleSports": "PADDLE", "Rowing": "ROW",
            "Cycling": "BIKE", "StrengthTraining": "STRENGTH", "FunctionalStrengthTraining": "STRENGTH",
            "Swimming": "SWIM", "Yoga": "YOGA", "HIIT": "HIIT", "Other": "WORKOUT", "Pickleball": "WORKOUT",
            "Other3000": "WORKOUT", "": "WORKOUT"
        ]
        for (name, word) in expected {
            #expect(WorkoutMarkers.Kind(typeName: name).word == word, "\(name)")
        }
        // Every kind has a word and a glyph, and the words are distinct.
        #expect(Set(WorkoutMarkers.Kind.allCases.map(\.word)).count == WorkoutMarkers.Kind.allCases.count)
        #expect(WorkoutMarkers.Kind.allCases.allSatisfy { !$0.glyph.isEmpty })
    }

    @Test("Every name the Health reader can produce maps to a kind the spec lists") func readerNames() {
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .running)) == .run)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .walking)) == .walk)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .hiking)) == .hike)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .paddleSports)) == .paddle)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .rowing)) == .row)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .cycling)) == .bike)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .traditionalStrengthTraining)) == .strength)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .functionalStrengthTraining)) == .strength)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .swimming)) == .swim)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .yoga)) == .yoga)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .highIntensityIntervalTraining)) == .hiit)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .other)) == .workout)
        #expect(WorkoutMarkers.Kind(typeName: HealthKitShareReader.name(for: .golf)) == .workout)
    }

    @Test("Durations read as minutes, then hours and minutes") func durations() {
        #expect(WorkoutMarkers.durationText(12 * 60) == "12 m")
        #expect(WorkoutMarkers.durationText(58 * 60) == "58 m")
        #expect(WorkoutMarkers.durationText(59 * 60 + 29) == "59 m")
        #expect(WorkoutMarkers.durationText(59 * 60 + 31) == "1 h")
        #expect(WorkoutMarkers.durationText(100 * 60) == "1 h 40 m")
        #expect(WorkoutMarkers.durationText(120 * 60) == "2 h")
        #expect(WorkoutMarkers.durationText(20) == "0 m")
        #expect(WorkoutMarkers.durationText(-5) == "0 m")
    }

    @Test("The chip says kind and length; the selected chip adds distance and heart rate") func labels() {
        let run = item(.run, from: 0, minutes: 12, km: 1.609344, heart: 151.6)
        #expect(WorkoutMarkers.label(run) == "RUN 12 m")
        #expect(WorkoutMarkers.detail(run, usesMiles: true) == "RUN 12 m \u{00B7} 1.0 mi \u{00B7} 152 bpm")
        #expect(WorkoutMarkers.detail(run, usesMiles: false) == "RUN 12 m \u{00B7} 1.6 km \u{00B7} 152 bpm")

        #expect(WorkoutMarkers.label(item(.paddle, from: 0, minutes: 58)) == "PADDLE 58 m")
        #expect(WorkoutMarkers.label(item(.strength, from: 0, minutes: 31)) == "STRENGTH 31 m")
        #expect(WorkoutMarkers.label(item(.walk, from: 0, minutes: 24)) == "WALK 24 m")
        #expect(WorkoutMarkers.label(item(.hike, from: 0, minutes: 100)) == "HIKE 1 h 40 m")

        // Nothing from Health: nothing made up.
        let bare = item(.strength, from: 0, minutes: 31)
        #expect(WorkoutMarkers.detail(bare, usesMiles: true) == "STRENGTH 31 m")
        #expect(
            WorkoutMarkers.detail(item(.paddle, from: 0, minutes: 58, heart: 138), usesMiles: true)
                == "PADDLE 58 m \u{00B7} 138 bpm"
        )
        #expect(WorkoutMarkers.distanceText(km: 0, usesMiles: false) == nil)
        #expect(WorkoutMarkers.distanceText(km: nil, usesMiles: false) == nil)
    }

    // MARK: - De-duplication

    @Test("A run recorded by two devices counts once: the longer one, with the other's missing values") func duplicates() {
        let watch = item(.run, from: 0, minutes: 12, km: nil, heart: 152)
        let phone = item(.run, from: 1, minutes: 10, km: 1.6, heart: 140)
        let kept = WorkoutMarkers.deduplicated([phone, watch])
        #expect(kept.count == 1)
        #expect(kept.first?.id == watch.id)
        #expect(kept.first?.averageHeartRate == 152)
        #expect(kept.first?.distanceKm == 1.6)
        // The order they arrive in does not matter.
        #expect(WorkoutMarkers.deduplicated([watch, phone]) == kept)
    }

    @Test("Different kinds, and the same kind at different times, are all kept, oldest first") func distinct() {
        let paddle = item(.paddle, from: 0, minutes: 58)
        let walkInside = item(.walk, from: 10, minutes: 20)
        let laterPaddle = item(.paddle, from: 58, minutes: 30)
        let run = item(.run, from: 200, minutes: 12)
        let kept = WorkoutMarkers.deduplicated([run, laterPaddle, walkInside, paddle])
        // Touching end to start is not an overlap.
        #expect(kept.map(\.id) == [paddle.id, walkInside.id, laterPaddle.id, run.id])
    }

    @Test("Three copies of one workout collapse to the longest") func threeCopies() {
        let a = item(.paddle, from: 0, minutes: 50)
        let b = item(.paddle, from: 2, minutes: 58)
        let c = item(.paddle, from: 30, minutes: 20, km: 8.4)
        let kept = WorkoutMarkers.deduplicated([a, b, c])
        #expect(kept.count == 1)
        #expect(kept.first?.id == b.id)
        #expect(kept.first?.distanceKm == 8.4)
    }

    @Test("Only finished workouts with a length become items") func itemsFromHealth() {
        let now = at(300)
        let items = WorkoutMarkers.items(
            from: [
                workout("Running", from: 100, minutes: 12, km: 1.61, heart: 152),
                workout("Running", from: 101, minutes: 11),
                workout("PaddleSports", from: 0, minutes: 58, km: 0, heart: 0),
                workout("Yoga", from: 50, minutes: 0),
                workout("Walking", from: 290, minutes: 30)
            ],
            now: now
        )
        #expect(items.map(\.kind) == [.paddle, .run])
        #expect(items.last?.distanceKm == 1.61)
        // Zero from Health is "no value".
        #expect(items.first?.distanceKm == nil && items.first?.averageHeartRate == nil)
    }

    @Test("The selected time finds the workout it falls inside") func itemAtDate() {
        let paddle = item(.paddle, from: 0, minutes: 58)
        let walk = item(.walk, from: 10, minutes: 20)
        let items = [paddle, walk]
        #expect(WorkoutMarkers.item(at: at(5), in: items)?.id == paddle.id)
        // Two kinds at once: the shorter, more specific one.
        #expect(WorkoutMarkers.item(at: at(15), in: items)?.id == walk.id)
        #expect(WorkoutMarkers.item(at: at(58), in: items)?.id == paddle.id)
        #expect(WorkoutMarkers.item(at: at(59), in: items) == nil)
        #expect(WorkoutMarkers.item(at: at(-1), in: items) == nil)
    }

    // MARK: - Clipping to the visible range

    @Test("Bands are clipped to the window and say which edges were cut") func bands() {
        let before = item(.run, from: -60, minutes: 30)
        let cutLeft = item(.paddle, from: -30, minutes: 60)
        let inside = item(.run, from: 120, minutes: 12)
        let cutRight = item(.hike, from: 330, minutes: 100)
        let after = item(.walk, from: 400, minutes: 10)
        let bands = WorkoutMarkers.bands(
            [before, cutLeft, inside, cutRight, after], windowStart: at(0), windowEnd: at(360)
        )
        #expect(bands.map(\.item.id) == [cutLeft.id, inside.id, cutRight.id])

        #expect(bands[0].startFraction == 0)
        #expect(abs(bands[0].endFraction - 30.0 / 360) < 1E-9)
        #expect(bands[0].startsBefore && !bands[0].endsAfter)

        #expect(abs(bands[1].startFraction - 120.0 / 360) < 1E-9)
        #expect(abs(bands[1].endFraction - 132.0 / 360) < 1E-9)
        #expect(!bands[1].startsBefore && !bands[1].endsAfter)
        #expect(abs(bands[1].midFraction - 126.0 / 360) < 1E-9)

        #expect(bands[2].endFraction == 1)
        #expect(!bands[2].startsBefore && bands[2].endsAfter)
    }

    @Test("A workout longer than the window fills it; an empty window has no bands") func bandEdges() {
        let long = item(.hike, from: -100, minutes: 600)
        let bands = WorkoutMarkers.bands([long], windowStart: at(0), windowEnd: at(360))
        #expect(bands.count == 1)
        #expect(bands[0].startFraction == 0 && bands[0].endFraction == 1)
        #expect(bands[0].startsBefore && bands[0].endsAfter)

        #expect(WorkoutMarkers.bands([long], windowStart: at(0), windowEnd: at(0)).isEmpty)
        #expect(WorkoutMarkers.bands([long], windowStart: at(10), windowEnd: at(0)).isEmpty)
        // Ending exactly where the window starts is outside it.
        let touching = item(.run, from: -12, minutes: 12)
        #expect(WorkoutMarkers.bands([touching], windowStart: at(0), windowEnd: at(360)).isEmpty)
        #expect(WorkoutMarkers.bands([], windowStart: at(0), windowEnd: at(360)).isEmpty)
    }

    // MARK: - Chip placement

    @Test("Chips sit over their bands, stay inside the chart and step down a row when they would meet") func chips() {
        let paddle = item(.paddle, from: 100, minutes: 58)
        let run = item(.run, from: 170, minutes: 12)
        let far = item(.walk, from: 320, minutes: 24)
        let edge = item(.run, from: 352, minutes: 12)
        let bands = WorkoutMarkers.bands([paddle, run, far, edge], windowStart: at(0), windowEnd: at(360))
        let places = WorkoutMarkers.chipPlaces(bands: bands, widths: [90, 70, 80, 70], chartWidth: 360)

        // 1 minute = 1 point here. The paddle's middle is 129, the run's 176: 90/2 + 70/2 + gaps do not fit.
        #expect(places[0] == WorkoutMarkers.ChipPlace(center: 129, row: 0))
        #expect(places[1] == WorkoutMarkers.ChipPlace(center: 176, row: 1))
        // Clear of the paddle's chip: back on the top row.
        #expect(places[2].row == 0)
        // Cut by the right edge: its middle is 356, the chip is pulled in to stay whole.
        #expect(places[3].center == 360 - 35 - 4)
        #expect(places[3].row == 1)
    }

    @Test("A pod tag on the top row pushes a chip down; a chip near the left edge is pulled in") func chipBlocked() {
        let run = item(.run, from: 2, minutes: 12)
        let bands = WorkoutMarkers.bands([run], windowStart: at(0), windowEnd: at(360))
        let free = WorkoutMarkers.chipPlaces(bands: bands, widths: [70], chartWidth: 360)
        #expect(free == [WorkoutMarkers.ChipPlace(center: 39, row: 0)])
        let blocked = WorkoutMarkers.chipPlaces(bands: bands, widths: [70], chartWidth: 360, blockedTopRow: [60 ... 170])
        #expect(blocked == [WorkoutMarkers.ChipPlace(center: 39, row: 1)])
        // More chips than rows: the last row takes the rest rather than dropping one.
        let pile = (0 ..< 5).map { _ in item(.run, from: 100, minutes: 12) }
        let piled = WorkoutMarkers.chipPlaces(
            bands: WorkoutMarkers.bands(pile, windowStart: at(0), windowEnd: at(360)),
            widths: Array(repeating: 70, count: 5),
            chartWidth: 360
        )
        // The fourth and fifth find every row taken and slide to the free place beside the first ones.
        #expect(piled.map(\.row) == [0, 1, 2, 0, 1])
        #expect(piled.map(\.center) == [106, 106, 106, 185, 185])
        // Nowhere to slide to within reach: the last row takes it, overlapping.
        let wide = WorkoutMarkers.chipPlaces(
            bands: WorkoutMarkers.bands(Array(pile.prefix(4)), windowStart: at(0), windowEnd: at(360)),
            widths: Array(repeating: 200, count: 4),
            chartWidth: 360
        )
        #expect(wide.map(\.row) == [0, 1, 2, 2])
        #expect(WorkoutMarkers.chipPlaces(bands: [], widths: [], chartWidth: 360).isEmpty)
    }

    // MARK: - The read

    private final class FakeReader: WorkoutMarkerReading, @unchecked Sendable {
        var accessRequested = true
        var result: [HealthShareWorkout] = []
        var fails = false
        private(set) var reads: [(from: Date, to: Date)] = []
        private(set) var accessQuestions = 0

        func workoutAccessWasRequested() async -> Bool {
            accessQuestions += 1
            return accessRequested
        }

        func workouts(from: Date, to: Date) async throws -> [HealthShareWorkout] {
            reads.append((from, to))
            if fails { throw CocoaError(.fileReadUnknown) }
            return result
        }

        var heartAccessRequested = true
        var heartFails = false
        var heartPoints: (Date, Date) -> [WorkoutMarkers.HeartPoint] = { _, _ in [] }
        private(set) var heartReads: [(from: Date, to: Date, seconds: Int)] = []
        private(set) var heartAccessQuestions = 0

        func heartRateAccessWasRequested() async -> Bool {
            heartAccessQuestions += 1
            return heartAccessRequested
        }

        func heartRate(from: Date, to: Date, every seconds: Int) async throws -> [WorkoutMarkers.HeartPoint] {
            heartReads.append((from, to, seconds))
            if heartFails { throw CocoaError(.fileReadUnknown) }
            return heartPoints(from, to)
        }
    }

    private final class Flags: @unchecked Sendable {
        var isOn = true
        var launchFinished = true
        var appReady = true
        var published: [[WorkoutMarkers.Item]] = []
        var heart: [[UUID: WorkoutMarkers.HeartTrace]] = []
    }

    private func service(_ reader: FakeReader, _ flags: Flags) -> WorkoutMarkerService {
        // Its own defaults with a maximum heart rate typed in, so no Auto read is mixed into these tests
        // and the app's own defaults are never written.
        let defaults = UserDefaults(suiteName: "WorkoutMarkersTests.fixed") ?? .standard
        defaults.set(180, forKey: HeartZoneSettings.storedKey)
        return WorkoutMarkerService(
            reader: reader,
            isOn: { flags.isOn },
            isLaunchFinished: { flags.launchFinished },
            isAppReady: { flags.appReady },
            publish: { flags.published.append($0) },
            defaults: defaults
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

    @Test("Switch off or safe mode: Health is not touched and the chart is cleared") func off() async {
        let reader = FakeReader()
        let flags = Flags()
        flags.isOn = false
        let outcome = await service(reader, flags).refresh(now: at(0), force: true)
        #expect(outcome == .off)
        #expect(reader.reads.isEmpty && reader.accessQuestions == 0)
        #expect(flags.published == [[]])
    }

    @Test("Locked or in the background: no read") func notReady() async {
        let reader = FakeReader()
        let flags = Flags()
        flags.appReady = false
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .notReady)
        #expect(reader.reads.isEmpty && reader.accessQuestions == 0)
        // Not counted as an attempt: the next one is not throttled.
        flags.appReady = true
        #expect(await service(reader, flags).refresh(now: at(1)) == .loaded(0))
    }

    @Test("Health access never requested: nothing is read and nothing is shown") func noAccess() async {
        let reader = FakeReader()
        reader.accessRequested = false
        reader.result = [workout("Running", from: -30, minutes: 12)]
        let flags = Flags()
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .noAccess)
        #expect(reader.reads.isEmpty)
        #expect(flags.published == [[]])
    }

    @Test("A read covers the chart's 72 hours and hands over the de-duplicated workouts") func loads() async {
        let reader = FakeReader()
        reader.result = [
            workout("PaddleSports", from: -200, minutes: 58),
            workout("Running", from: -60, minutes: 12, heart: 152),
            workout("Running", from: -59, minutes: 10, km: 1.6)
        ]
        let flags = Flags()
        let outcome = await service(reader, flags).refresh(now: at(0))
        #expect(outcome == .loaded(2))
        #expect(reader.reads.count == 1)
        #expect(reader.reads.first?.from == at(-72 * 60))
        #expect(reader.reads.first?.to == at(0))
        #expect(flags.published.count == 1)
        #expect(flags.published.first?.map(WorkoutMarkers.label) == ["PADDLE 58 m", "RUN 12 m"])
        #expect(flags.published.first?.last?.distanceKm == 1.6)
    }

    @Test("At most one read per five minutes unless a sync or a switch asks") func throttle() async {
        let reader = FakeReader()
        let flags = Flags()
        let service = service(reader, flags)
        #expect(await service.refresh(now: at(0)) == .loaded(0))
        #expect(await service.refresh(now: at(4)) == .throttled)
        #expect(reader.reads.count == 1)
        #expect(await service.refresh(now: at(4), force: true) == .loaded(0))
        #expect(await service.refresh(now: at(8)) == .throttled)
        #expect(await service.refresh(now: at(9)) == .loaded(0))
        // A clock that went backwards does not block reads.
        #expect(await service.refresh(now: at(-60)) == .loaded(0))
        #expect(reader.reads.count == 4)
    }

    @Test("A failed read leaves the chart as it was") func failedRead() async {
        let reader = FakeReader()
        reader.result = [workout("Running", from: -60, minutes: 12)]
        let flags = Flags()
        let service = service(reader, flags)
        #expect(await service.refresh(now: at(0)) == .loaded(1))
        reader.fails = true
        #expect(await service.refresh(now: at(10)) == .failed)
        #expect(flags.published.count == 1)
    }

    // MARK: - The switch

    @Test("The switch is on by default, off when stored off and off in safe mode") func addOnSwitch() throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let key = BaysylAddOns.workoutMarkersKey
        #expect(BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: false))
        #expect(!BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: true))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).workoutMarkers == true)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: true).workoutMarkers == false)
        defaults.set(false, forKey: key)
        #expect(!BaysylAddOns.isOn(key: key, defaults: defaults, safeMode: false))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).workoutMarkers == false)
        #expect(BaysylAddOnState.reportedDefaults[key] == true)
    }

    @Test("The setting is reported as trioSettings.baysyl.workoutMarkers and counts in the fingerprint") func reported() throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let on = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        let data = try JSONCoding.encoder.encode(on)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["workoutMarkers"] as? Bool == true)
        #expect(on.reportLine.hasSuffix("workout markers on"))

        defaults.set(false, forKey: BaysylAddOns.workoutMarkersKey)
        let off = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(off.fingerprintForm != on.fingerprintForm)
        #expect(off.reportLine.hasSuffix("workout markers off"))

        // A snapshot written before the switch existed still decodes.
        var old = json
        old.removeValue(forKey: "workoutMarkers")
        let decoded = try JSONCoding.decoder.decode(
            BaysylAddOnState.self, from: JSONSerialization.data(withJSONObject: old)
        )
        #expect(decoded.workoutMarkers == nil)
    }

    // MARK: - Heart rate: zones, the Auto maximum, the line, the chip

    @Test("Zones: five by share of the maximum, the edges belong to the higher zone") func zones() {
        #expect(HeartZones.bounds(maximumHeartRate: 185) == [111, 130, 148, 167])
        #expect(HeartZones.bounds(maximumHeartRate: 200) == [120, 140, 160, 180])
        let expected: [(Double, Int)] = [
            (60, 1), (119, 1), (119.4, 1), (119.5, 2), (120, 2), (139, 2), (140, 3), (159, 3), (160, 4), (179, 4),
            (180, 5), (200, 5), (230, 5)
        ]
        for (bpm, zone) in expected {
            #expect(HeartZones.zone(bpm: bpm, maximumHeartRate: 200) == zone, "\(bpm)")
        }
        #expect(HeartZones.zone(bpm: 122, maximumHeartRate: 185) == 2)
        #expect(HeartZones.rangeTexts(maximumHeartRate: 185) == [
            "Z1 under 111", "Z2 111-129", "Z3 130-147", "Z4 148-166", "Z5 167+"
        ])
        // The ranges and the zone agree at every whole heart rate.
        for maximum in [120, 150, 173, 185, 220] {
            let bounds = HeartZones.bounds(maximumHeartRate: maximum)
            for (index, bound) in bounds.enumerated() {
                #expect(HeartZones.zone(bpm: Double(bound), maximumHeartRate: maximum) == index + 2)
                #expect(HeartZones.zone(bpm: Double(bound - 1), maximumHeartRate: maximum) == index + 1)
            }
        }
    }

    @Test("Auto maximum: the highest workout heart rate, floor 150, ceiling 210, 180 with none") func autoMaximum() {
        #expect(HeartZones.autoMaximum(workoutMaximums: [171, 186.4, 160]) == 186)
        #expect(HeartZones.autoMaximum(workoutMaximums: [132]) == 150)
        #expect(HeartZones.autoMaximum(workoutMaximums: [240]) == 210)
        #expect(HeartZones.autoMaximum(workoutMaximums: []) == 180)
        #expect(HeartZones.autoMaximum(workoutMaximums: [0, -4]) == 180)
    }

    @Test("In use: a typed number from 120 to 220 wins, anything else is Auto") func inUse() {
        #expect(HeartZones.inUse(stored: 190, auto: 176) == .init(value: 190, source: .set))
        #expect(HeartZones.inUse(stored: 0, auto: 176) == .init(value: 176, source: .auto))
        #expect(HeartZones.inUse(stored: 119, auto: 176) == .init(value: 176, source: .auto))
        #expect(HeartZones.inUse(stored: 221, auto: 0) == .init(value: 180, source: .auto))
        #expect(HeartZones.inUse(stored: 120, auto: 0).source == .set)
        #expect(HeartZones.inUse(stored: 220, auto: 0).source == .set)
        #expect(HeartZones.typed("") == .auto)
        #expect(HeartZones.typed("  ") == .auto)
        #expect(HeartZones.typed("185") == .value(185))
        #expect(HeartZones.typed("119") == .invalid)
        #expect(HeartZones.typed("221") == .invalid)
        #expect(HeartZones.typed("18") == .invalid)
        #expect(HeartZones.typed("abc") == .invalid)
        #expect(HeartZones.inUseLine(.init(value: 190, source: .set), autoKnown: true) == "In use: 190 (your number).")
        #expect(
            HeartZones.inUseLine(.init(value: 176, source: .auto), autoKnown: true)
                .hasPrefix("In use: 176 (Auto: the highest")
        )
        #expect(HeartZones.inUseLine(.init(value: 180, source: .auto), autoKnown: false).contains("no workout heart rate"))
    }

    @Test("Auto is worked out when missing or a day old, never while a number is typed") func autoDue() throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(HeartZoneSettings.inUse(defaults: defaults) == .init(value: 180, source: .auto))
        #expect(HeartZoneSettings.autoIsDue(defaults: defaults, now: at(0)))
        HeartZoneSettings.storeAuto(176, defaults: defaults, now: at(0))
        #expect(HeartZoneSettings.inUse(defaults: defaults) == .init(value: 176, source: .auto))
        #expect(!HeartZoneSettings.autoIsDue(defaults: defaults, now: at(23 * 60)))
        #expect(HeartZoneSettings.autoIsDue(defaults: defaults, now: at(24 * 60)))
        #expect(HeartZoneSettings.autoIsDue(defaults: defaults, now: at(-5)))
        defaults.set(190, forKey: HeartZoneSettings.storedKey)
        #expect(!HeartZoneSettings.autoIsDue(defaults: defaults, now: at(48 * 60)))
        #expect(HeartZoneSettings.inUse(defaults: defaults) == .init(value: 190, source: .set))
    }

    private func samples(from start: Double, minutes: Double, count: Int, bpm: (Int) -> Double) -> [WorkoutMarkers.HeartPoint] {
        (0 ..< count).map {
            WorkoutMarkers.HeartPoint(date: at(start + minutes * (Double($0) + 0.5) / Double(count)), bpm: bpm($0))
        }
    }

    @Test("The line: at most 60 bucket means, in time order, nothing from outside the workout") func downsampling() {
        // 600 samples over an hour, rising 100 to 160: ten per bucket.
        let dense = samples(from: 0, minutes: 60, count: 600) { 100 + Double($0) * 0.1 }
        let trace = WorkoutMarkers.heartTrace(samples: dense, start: at(0), end: at(60))
        #expect(trace.points.count == 60)
        #expect(trace.points.map(\.date) == trace.points.map(\.date).sorted())
        #expect(abs(trace.points[0].bpm - 100.45) < 0.001)
        #expect(abs(trace.points[59].bpm - 159.45) < 0.001)
        #expect(abs((trace.average ?? 0) - 129.95) < 0.001)
        #expect(abs((trace.maximum ?? 0) - 159.45) < 0.001)
        #expect(trace.points.allSatisfy { $0.date >= at(0) && $0.date <= at(60) })

        // Fewer samples than buckets: each is its own point. Empty buckets give no point.
        let sparse = samples(from: 0, minutes: 60, count: 5) { _ in 120 }
        #expect(WorkoutMarkers.heartTrace(samples: sparse, start: at(0), end: at(60)).points.count == 5)

        // Outside the workout, and values that are no heart rate, are dropped.
        let stray = [
            WorkoutMarkers.HeartPoint(date: at(-1), bpm: 150), WorkoutMarkers.HeartPoint(date: at(61), bpm: 150),
            WorkoutMarkers.HeartPoint(date: at(10), bpm: 0), WorkoutMarkers.HeartPoint(date: at(10), bpm: 400),
            WorkoutMarkers.HeartPoint(date: at(60), bpm: 140)
        ]
        #expect(WorkoutMarkers.heartTrace(samples: stray, start: at(0), end: at(60)).points == [
            WorkoutMarkers.HeartPoint(date: at(60), bpm: 140)
        ])
        #expect(WorkoutMarkers.heartTrace(samples: dense, start: at(60), end: at(60)).isEmpty)
        #expect(WorkoutMarkers.heartTrace(samples: [], start: at(0), end: at(60)).average == nil)

        #expect(WorkoutMarkers.traceBucketSeconds(duration: 12 * 60) == 12)
        #expect(WorkoutMarkers.traceBucketSeconds(duration: 58 * 60) == 58)
        #expect(WorkoutMarkers.traceBucketSeconds(duration: 60) == 5)
        #expect(WorkoutMarkers.traceBucketSeconds(duration: 3 * 60 * 60 + 1) == 181)
    }

    @Test("The heart rate at a scrubbed time: between the points, nil outside and across a hole") func heartAtTime() {
        let trace = WorkoutMarkers.HeartTrace(points: [
            .init(date: at(0), bpm: 100), .init(date: at(2), bpm: 140), .init(date: at(10), bpm: 150)
        ])
        #expect(trace.bpm(at: at(0)) == 100)
        #expect(trace.bpm(at: at(1)) == 120)
        #expect(trace.bpm(at: at(2)) == 140)
        #expect(trace.bpm(at: at(-1)) == nil)
        #expect(trace.bpm(at: at(11)) == nil)
        // An 8-minute hole in the readings.
        #expect(trace.bpm(at: at(6)) == nil)
        #expect(trace.bpm(at: at(6), maximumGap: 600) == 145)
        #expect(WorkoutMarkers.HeartTrace(points: []).bpm(at: at(0)) == nil)
    }

    @Test("The line's own scale: 40% of the maximum at the strip's bottom, the maximum at its top") func traceScale() {
        #expect(WorkoutMarkers.traceLevel(bpm: 80, maximumHeartRate: 200) == 0)
        #expect(WorkoutMarkers.traceLevel(bpm: 200, maximumHeartRate: 200) == 1)
        #expect(WorkoutMarkers.traceLevel(bpm: 140, maximumHeartRate: 200) == 0.5)
        #expect(WorkoutMarkers.traceLevel(bpm: 40, maximumHeartRate: 200) == 0)
        #expect(WorkoutMarkers.traceLevel(bpm: 230, maximumHeartRate: 200) == 1)
        #expect(WorkoutMarkers.traceY(bpm: 80, maximumHeartRate: 200) == WorkoutMarkers.traceStripBottom)
        #expect(abs(WorkoutMarkers.traceY(bpm: 200, maximumHeartRate: 200) - WorkoutMarkers.traceStripTop) < 1E-9)
        // Always inside the strip, which is in the upper half of the pane and under the chips.
        #expect(WorkoutMarkers.traceStripTop > 0.1 && WorkoutMarkers.traceStripBottom < 0.5)
        for bpm in stride(from: 30.0, through: 250, by: 10) {
            let y = WorkoutMarkers.traceY(bpm: bpm, maximumHeartRate: 185)
            #expect(y >= WorkoutMarkers.traceStripTop - 1E-9 && y <= WorkoutMarkers.traceStripBottom + 1E-9)
        }
    }

    @Test("The chip: average and zone always, distance, max and now while scrubbing") func chipText() {
        var run = item(.run, from: 0, minutes: 20, km: 1.609344, heart: 122)
        let trace = WorkoutMarkers.HeartTrace(points: [.init(date: at(0), bpm: 100), .init(date: at(4), bpm: 160)])
        let plain = WorkoutMarkers.chip(run, trace: trace, maximumHeartRate: 185, selected: nil, usesMiles: true)
        #expect(plain == .init(lead: "RUN 20 m", heart: "122 Z2"))
        #expect(plain.flat == "RUN 20 m \u{00B7} \u{2665} 122 Z2")

        // Scrubbing: the workout has no maximum of its own, so the line's is used.
        let scrub = WorkoutMarkers.chip(run, trace: trace, maximumHeartRate: 185, selected: at(2), usesMiles: true)
        #expect(scrub.flat == "RUN 20 m \u{00B7} 1.0 mi \u{00B7} \u{2665} 122 Z2 \u{00B7} max 160 \u{00B7} now 130")
        run.maximumHeartRate = 171
        let late = WorkoutMarkers.chip(run, trace: trace, maximumHeartRate: 185, selected: at(10), usesMiles: false)
        #expect(late.flat == "RUN 20 m \u{00B7} 1.6 km \u{00B7} \u{2665} 122 Z2 \u{00B7} max 171")
        let noLine = WorkoutMarkers.chip(run, trace: nil, maximumHeartRate: 150, selected: at(2), usesMiles: false)
        #expect(noLine.heart == "122 Z4 \u{00B7} max 171")

        // No heart rate anywhere: the chip is as it was. Only a line: its mean is the average.
        let bare = item(.paddle, from: 0, minutes: 58)
        #expect(
            WorkoutMarkers.chip(bare, trace: nil, maximumHeartRate: 185, selected: nil, usesMiles: true)
                == .init(lead: "PADDLE 58 m", heart: nil)
        )
        #expect(
            WorkoutMarkers.chip(bare, trace: nil, maximumHeartRate: 185, selected: nil, usesMiles: true)
                .flat == "PADDLE 58 m"
        )
        #expect(WorkoutMarkers.chip(bare, trace: trace, maximumHeartRate: 185, selected: nil, usesMiles: true).heart == "130 Z3")
    }

    @Test("A workout recorded twice keeps the maximum heart rate of either copy") func maximumMerged() {
        let now = at(0)
        var long = workout("Running", from: -60, minutes: 12, heart: 152)
        var short = workout("Running", from: -59, minutes: 10)
        short.maximumHeartRate = 171
        #expect(WorkoutMarkers.items(from: [long, short], now: now).first?.maximumHeartRate == 171)
        long.maximumHeartRate = 168
        #expect(WorkoutMarkers.items(from: [long, short], now: now).first?.maximumHeartRate == 168)
    }

    // MARK: - Heart rate: the read

    private func heartService(_ reader: FakeReader, _ flags: Flags, _ defaults: UserDefaults) -> WorkoutMarkerService {
        WorkoutMarkerService(
            reader: reader,
            isOn: { flags.isOn },
            isLaunchFinished: { flags.launchFinished },
            isAppReady: { flags.appReady },
            publish: { flags.published.append($0) },
            publishHeart: { flags.heart.append($0) },
            defaults: defaults
        )
    }

    @Test("Heart rate is read once per workout, only for workouts on the chart") func heartOncePerWorkout() async throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reader = FakeReader()
        let paddle = workout("PaddleSports", from: -200, minutes: 58, heart: 128)
        let run = workout("Running", from: -60, minutes: 12, heart: 152)
        reader.result = [paddle, run]
        reader.heartPoints = { from, _ in [.init(date: from.addingTimeInterval(30), bpm: 130)] }
        let flags = Flags()
        let service = heartService(reader, flags, defaults)

        #expect(await service.refresh(now: at(0)) == .loaded(2))
        #expect(reader.heartReads.map(\.from) == [paddle.start, run.start])
        #expect(reader.heartReads.map(\.to) == [paddle.end, run.end])
        #expect(reader.heartReads.map(\.seconds) == [58, 12])
        #expect(
            flags.heart.last?.keys.sorted { $0.uuidString < $1.uuidString }
                == [paddle.uuid, run.uuid].sorted { $0.uuidString < $1.uuidString }
        )

        // Both ended over half an hour ago: never asked for again.
        #expect(await service.refresh(now: at(10)) == .loaded(2))
        #expect(reader.heartReads.count == 2)
        #expect(flags.heart.last?.count == 2)

        // A new workout: only that one is read. One that left the list is forgotten.
        let walk = workout("Walking", from: 15, minutes: 20)
        reader.result = [run, walk]
        #expect(await service.refresh(now: at(70)) == .loaded(2))
        #expect(reader.heartReads.count == 3)
        #expect(reader.heartReads.last?.from == walk.start)
        #expect(Set(flags.heart.last.map { Array($0.keys) } ?? []) == [run.uuid, walk.uuid])
    }

    @Test("A workout that has just ended is read again until it has been over for half an hour") func heartSettles() async throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reader = FakeReader()
        reader.result = [workout("Running", from: -22, minutes: 12)]
        let flags = Flags()
        let service = heartService(reader, flags, defaults)
        // Nothing from the watch yet: no line, and not remembered as empty.
        #expect(await service.refresh(now: at(0)) == .loaded(1))
        #expect(flags.heart.last == [:])
        reader.heartPoints = { from, _ in [.init(date: from.addingTimeInterval(30), bpm: 150)] }
        #expect(await service.refresh(now: at(6)) == .loaded(1))
        #expect(flags.heart.last?.count == 1)
        #expect(await service.refresh(now: at(21)) == .loaded(1))
        #expect(reader.heartReads.count == 3)
        #expect(await service.refresh(now: at(40)) == .loaded(1))
        #expect(reader.heartReads.count == 3)
    }

    @Test("Heart-rate access never requested: no heart-rate read, no line, workouts still shown") func heartNoAccess() async throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reader = FakeReader()
        reader.heartAccessRequested = false
        reader.result = [workout("Running", from: -60, minutes: 12, heart: 152)]
        let flags = Flags()
        #expect(await heartService(reader, flags, defaults).refresh(now: at(0)) == .loaded(1))
        #expect(reader.heartReads.isEmpty)
        #expect(flags.heart == [[:]])
        #expect(flags.published.last?.first?.averageHeartRate == 152)
    }

    @Test("Switch off, safe mode, launching, locked: no heart-rate read; off clears the lines") func heartGuards() async throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reader = FakeReader()
        reader.result = [workout("Running", from: -60, minutes: 12)]
        let flags = Flags()
        let service = heartService(reader, flags, defaults)
        flags.launchFinished = false
        #expect(await service.refresh(now: at(0), force: true) == .launching)
        flags.launchFinished = true
        flags.appReady = false
        #expect(await service.refresh(now: at(0), force: true) == .notReady)
        flags.appReady = true
        flags.isOn = false
        #expect(await service.refresh(now: at(0), force: true) == .off)
        #expect(reader.heartReads.isEmpty && reader.heartAccessQuestions == 0 && reader.reads.isEmpty)
        #expect(flags.heart == [[:]])
        #expect(defaults.object(forKey: HeartZoneSettings.autoValueKey) == nil)
        // A failed heart-rate read is no line, and the workouts stay.
        flags.isOn = true
        reader.heartFails = true
        #expect(await service.refresh(now: at(0), force: true) == .loaded(1))
        #expect(flags.heart.last == [:])
        #expect(flags.published.last?.count == 1)
    }

    @Test("Auto maximum: read from 90 days of workouts at most once a day, not while a number is set") func autoRead() async throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reader = FakeReader()
        var old = workout("Running", from: -80 * 24 * 60, minutes: 30)
        old.maximumHeartRate = 187
        reader.result = [old]
        let flags = Flags()
        let service = heartService(reader, flags, defaults)

        #expect(await service.refresh(now: at(0)) == .loaded(1))
        #expect(reader.reads.count == 2)
        #expect(reader.reads.last?.from == at(-90 * 24 * 60))
        #expect(HeartZoneSettings.inUse(defaults: defaults) == .init(value: 187, source: .auto))

        #expect(await service.refresh(now: at(60)) == .loaded(1))
        #expect(reader.reads.count == 3)
        #expect(await service.refresh(now: at(24 * 60 + 1)) == .loaded(1))
        #expect(reader.reads.count == 5)

        defaults.set(175, forKey: HeartZoneSettings.storedKey)
        #expect(await service.refresh(now: at(72 * 60)) == .loaded(1))
        #expect(reader.reads.count == 6)
        #expect(HeartZoneSettings.inUse(defaults: defaults) == .init(value: 175, source: .set))
    }

    @Test("The maximum heart rate and its source are in the snapshot and its fingerprint") func heartReported() throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let fresh = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(fresh.maxHeartRate == 180 && fresh.maxHeartRateSource == "auto")
        HeartZoneSettings.storeAuto(187, defaults: defaults, now: at(0))
        let auto = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        let json = try #require(
            JSONSerialization.jsonObject(with: try JSONCoding.encoder.encode(auto)) as? [String: Any]
        )
        #expect(json["maxHeartRate"] as? Int == 187)
        #expect(json["maxHeartRateSource"] as? String == "auto")
        #expect(auto.fingerprintForm != fresh.fingerprintForm)
        // The same Auto value worked out again the next day changes nothing that is sent.
        HeartZoneSettings.storeAuto(187, defaults: defaults, now: at(24 * 60))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).fingerprintForm == auto.fingerprintForm)
        defaults.set(175, forKey: HeartZoneSettings.storedKey)
        let set = BaysylAddOnState.current(defaults: defaults, safeMode: true)
        #expect(set.maxHeartRate == 175 && set.maxHeartRateSource == "set")
        #expect(set.fingerprintForm != auto.fingerprintForm)
        // A snapshot written before the setting existed still decodes.
        var before = json
        before.removeValue(forKey: "maxHeartRate")
        before.removeValue(forKey: "maxHeartRateSource")
        let decoded = try JSONCoding.decoder.decode(
            BaysylAddOnState.self, from: JSONSerialization.data(withJSONObject: before)
        )
        #expect(decoded.maxHeartRate == nil && decoded.maxHeartRateSource == nil)
    }

    // MARK: Zone boundaries typed by the user or filled from the resting heart rate (build 20)

    @Test("Validation: four numbers, 60 to 230, strictly increasing") func zoneValidation() {
        #expect(HeartZones.isValid([111, 130, 148, 167]))
        #expect(HeartZones.isValid([60, 61, 62, 230]))
        #expect(!HeartZones.isValid([59, 130, 148, 167]))
        #expect(!HeartZones.isValid([111, 130, 148, 231]))
        #expect(!HeartZones.isValid([111, 111, 148, 167]))
        #expect(!HeartZones.isValid([111, 148, 130, 167]))
        #expect(!HeartZones.isValid([111, 130, 148]))
        #expect(!HeartZones.isValid([111, 130, 148, 167, 180]))
        #expect(!HeartZones.isValid([]))
        // Every maximum the user may set gives valid percent boundaries.
        for maximum in HeartZones.settingRange {
            #expect(HeartZones.isValid(HeartZones.bounds(maximumHeartRate: maximum)), "\(maximum)")
        }

        #expect(HeartZones.typedBounds(["111", " 130 ", "148", "167"]) == .value([111, 130, 148, 167]))
        #expect(HeartZones.typedBounds(["111", "", "148", "167"]) == .invalid)
        #expect(HeartZones.typedBounds(["111", "13", "148", "167"]) == .invalid)
        #expect(HeartZones.typedBounds(["111", "abc", "148", "167"]) == .invalid)
        #expect(HeartZones.typedBounds(["111", "130", "148"]) == .invalid)
        #expect(HeartZones.typedBounds(["167", "148", "130", "111"]) == .invalid)

        #expect(HeartZones.encode([111, 130, 148, 167]) == "111,130,148,167")
        #expect(HeartZones.decode("111,130,148,167") == [111, 130, 148, 167])
        #expect(HeartZones.decode("") == nil)
        #expect(HeartZones.decode("111,130,148") == nil)
        #expect(HeartZones.decode("111,,148,167") == nil)
        #expect(HeartZones.decode("111,x,148,167") == nil)
    }

    @Test("Zone lookup from boundaries, and the range texts") func zoneLookupFromBounds() {
        let bounds = [100, 125, 150, 170]
        for (
            bpm,
            zone
        ) in [
                (60.0, 1),
                (99.4, 1),
                (99.5, 2),
                (100, 2),
                (124, 2),
                (125, 3),
                (149, 3),
                (150, 4),
                (169, 4),
                (170, 5),
                (210, 5)
            ]
            {
                #expect(HeartZones.zone(bpm: bpm, bounds: bounds) == zone, "\(bpm)")
            }
            // The percent form is the same lookup on the percent boundaries.
            for bpm in stride(from: 80.0, through: 200, by: 7) {
                #expect(
                    HeartZones.zone(bpm: bpm, maximumHeartRate: 185)
                        == HeartZones.zone(bpm: bpm, bounds: HeartZones.bounds(maximumHeartRate: 185))
                )
            }
            #expect(HeartZones.rangeTexts(bounds: bounds) == [
                "Z1 under 100", "Z2 100-124", "Z3 125-149", "Z4 150-169", "Z5 170+"
            ])
            #expect(
                HeartZones.rangeTexts(bounds: HeartZones.bounds(maximumHeartRate: 185))
                    == HeartZones.rangeTexts(maximumHeartRate: 185)
            )
            #expect(HeartZones.rangeTexts(bounds: [1, 2]).isEmpty)
    }

    @Test("From resting heart rate: 60, 70, 80 and 90 percent of the reserve") func restingZones() {
        #expect(HeartZones.reservePercents == [60, 70, 80, 90])
        // Resting 50, maximum 190: reserve 140 -> 134, 148, 162, 176.
        #expect(HeartZones.restingBounds(resting: 50, maximumHeartRate: 190) == [134, 148, 162, 176])
        // Rounded up, like the percent boundaries: resting 53, maximum 187, reserve 134 -> 80.4, 93.8, 107.2, 120.6.
        #expect(HeartZones.restingBounds(resting: 53, maximumHeartRate: 187) == [134, 147, 161, 174])
        #expect(HeartZones.restingBounds(resting: 29, maximumHeartRate: 190) == nil)
        #expect(HeartZones.restingBounds(resting: 111, maximumHeartRate: 190) == nil)
        #expect(HeartZones.restingBounds(resting: 100, maximumHeartRate: 100) == nil)
        // A reserve too small to give four different whole numbers is refused.
        #expect(HeartZones.restingBounds(resting: 100, maximumHeartRate: 105) == nil)

        #expect(HeartZones.restingAverage([52, 54.4, 50]) == 52)
        #expect(HeartZones.restingAverage([51, 52]) == 52) // 51.5 rounds up
        #expect(HeartZones.restingAverage([0, -3, .nan]) == nil)
        #expect(HeartZones.restingAverage([]) == nil)
    }

    @Test("Zones in use: stored ones when valid, otherwise percent of the maximum; stored and cleared") func zonesStored() throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(HeartZoneSettings.zones(defaults: defaults) == .init(bounds: [108, 126, 144, 162], source: .percent))
        defaults.set(200, forKey: HeartZoneSettings.storedKey)
        #expect(HeartZoneSettings.zones(defaults: defaults) == .init(bounds: [120, 140, 160, 180], source: .percent))

        #expect(HeartZoneSettings.storeZones([100, 125, 150, 170], source: .custom, defaults: defaults))
        #expect(HeartZoneSettings.zones(defaults: defaults) == .init(bounds: [100, 125, 150, 170], source: .custom))
        // Custom zones do not follow the maximum heart rate.
        defaults.set(180, forKey: HeartZoneSettings.storedKey)
        #expect(HeartZoneSettings.zones(defaults: defaults).bounds == [100, 125, 150, 170])

        #expect(HeartZoneSettings.storeZones([134, 148, 162, 176], source: .resting, defaults: defaults))
        #expect(HeartZoneSettings.zones(defaults: defaults) == .init(bounds: [134, 148, 162, 176], source: .resting))

        // Refused: invalid boundaries, and "percent" is not something to store.
        #expect(!HeartZoneSettings.storeZones([134, 130, 162, 176], source: .custom, defaults: defaults))
        #expect(!HeartZoneSettings.storeZones([134, 148, 162, 176], source: .percent, defaults: defaults))
        #expect(HeartZoneSettings.zones(defaults: defaults).source == .resting)

        // A damaged stored value falls back to percent.
        defaults.set("134,148", forKey: HeartZoneSettings.zonesKey)
        #expect(HeartZoneSettings.zones(defaults: defaults) == .init(bounds: [108, 126, 144, 162], source: .percent))
        defaults.set("200,148,162,176", forKey: HeartZoneSettings.zonesKey)
        #expect(HeartZoneSettings.zones(defaults: defaults).source == .percent)

        HeartZoneSettings.storeZones([100, 125, 150, 170], source: .custom, defaults: defaults)
        HeartZoneSettings.clearZones(defaults: defaults)
        #expect(HeartZoneSettings.zones(defaults: defaults) == .init(bounds: [108, 126, 144, 162], source: .percent))
        #expect(defaults.object(forKey: HeartZoneSettings.zonesSourceKey) == nil)
    }

    @Test("The chip uses the user's zone boundaries when they are set") func chipUsesCustomZones() {
        var run = item(.run, from: 0, minutes: 12, km: 2.4, heart: 152)
        run.maximumHeartRate = 171
        // Percent of 185: 152 is Z4 (148 to 166).
        #expect(WorkoutMarkers.chip(run, trace: nil, maximumHeartRate: 185, selected: nil, usesMiles: true).heart == "152 Z4")
        #expect(
            WorkoutMarkers.chip(
                run, trace: nil, maximumHeartRate: 185, zoneBounds: [120, 140, 160, 175], selected: nil, usesMiles: true
            ).heart == "152 Z3"
        )
        // While scrubbing too.
        #expect(
            WorkoutMarkers.chip(
                run, trace: nil, maximumHeartRate: 185, zoneBounds: [100, 120, 140, 150], selected: at(2), usesMiles: true
            ).heart == "152 Z5 \u{00B7} max 171"
        )
        // Boundaries that are not valid are ignored.
        #expect(
            WorkoutMarkers.chip(
                run, trace: nil, maximumHeartRate: 185, zoneBounds: [160, 140, 120, 100], selected: nil, usesMiles: true
            ).heart == "152 Z4"
        )
    }

    @Test("The zone boundaries and their source are in the snapshot and its fingerprint") func zonesReported() throws {
        let name = "WorkoutMarkersTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let fresh = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(fresh.heartZones == [108, 126, 144, 162] && fresh.heartZonesSource == "percent")

        HeartZoneSettings.storeZones([100, 125, 150, 170], source: .custom, defaults: defaults)
        // Reported as stored, in safe mode too (a display setting, not an add-on).
        let custom = BaysylAddOnState.current(defaults: defaults, safeMode: true)
        #expect(custom.heartZones == [100, 125, 150, 170] && custom.heartZonesSource == "custom")
        #expect(custom.fingerprintForm.heartZones == [100, 125, 150, 170])

        HeartZoneSettings.storeZones([134, 148, 162, 176], source: .resting, defaults: defaults)
        let resting = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(resting.heartZonesSource == "resting")
        let forms = [fresh, BaysylAddOnState.current(defaults: defaults, safeMode: false), resting].map(\.fingerprintForm)
        #expect(forms[0] != forms[1])

        let json = try #require(
            JSONSerialization.jsonObject(with: try JSONCoding.encoder.encode(resting)) as? [String: Any]
        )
        #expect(json["heartZones"] as? [Int] == [134, 148, 162, 176])
        #expect(json["heartZonesSource"] as? String == "resting")
        var before = json
        before.removeValue(forKey: "heartZones")
        before.removeValue(forKey: "heartZonesSource")
        let decoded = try JSONCoding.decoder.decode(
            BaysylAddOnState.self, from: JSONSerialization.data(withJSONObject: before)
        )
        #expect(decoded.heartZones == nil && decoded.heartZonesSource == nil)
    }

    @Test("Settings text: where the zones came from, and what the resting fill says") func zoneSettingsText() {
        #expect(HealthShareSettingsSection.zoneRowTitles.count == 4)
        #expect(HealthShareSettingsSection.zonesRestingTitle == "From resting heart rate")
        #expect(HealthShareSettingsSection.zonesResetTitle == "Reset from max heart rate")
        #expect(HealthShareSettingsSection.zonesSourceLine(.percent).contains("percent"))
        #expect(HealthShareSettingsSection.zonesSourceLine(.custom).contains("your numbers"))
        #expect(HealthShareSettingsSection.zonesSourceLine(.resting).contains("resting"))
        #expect(
            HealthShareSettingsSection.restingNote(resting: 52, maximumHeartRate: 187, accessAsked: true)
                == "Filled from resting 52 (30-day average) and maximum 187."
        )
        #expect(
            HealthShareSettingsSection.restingNote(resting: nil, maximumHeartRate: 187, accessAsked: true)
                .contains("no resting")
        )
        #expect(
            HealthShareSettingsSection.restingNote(resting: 52, maximumHeartRate: 187, accessAsked: false)
                .contains("not been allowed")
        )
        #expect(
            HealthShareSettingsSection.restingNote(resting: 100, maximumHeartRate: 104, accessAsked: true)
                .contains("Nothing was changed")
        )
    }
}
