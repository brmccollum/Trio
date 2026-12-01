import Foundation

// "Workouts on the chart": the pure part. Display only.
//
// Workouts already read from Apple Health (read only, see `HealthKitShareReader`) are reduced here to what the
// Home chart draws: one item per workout, a short label, and where its band falls in the visible time range.
// Nothing in this file touches HealthKit, the network, settings, the pump, the CGM or the algorithm.

enum WorkoutMarkers {
    /// The short word on the chip.
    enum Kind: String, CaseIterable, Equatable {
        case run
        case walk
        case hike
        case paddle
        case row
        case bike
        case strength
        case swim
        case yoga
        case hiit
        case workout

        /// From the one-word type name the Health reader produces (`HealthKitShareReader.name(for:)`).
        /// Anything not listed is a plain "WORKOUT".
        init(typeName: String) {
            switch typeName {
            case "Running": self = .run
            case "Walking": self = .walk
            case "Hiking": self = .hike
            case "PaddleSports": self = .paddle
            case "Rowing": self = .row
            case "Cycling": self = .bike
            case "FunctionalStrengthTraining",
                 "StrengthTraining": self = .strength
            case "Swimming": self = .swim
            case "Yoga": self = .yoga
            case "HIIT": self = .hiit
            default: self = .workout
            }
        }

        var word: String {
            switch self {
            case .run: return "RUN"
            case .walk: return "WALK"
            case .hike: return "HIKE"
            case .paddle: return "PADDLE"
            case .row: return "ROW"
            case .bike: return "BIKE"
            case .strength: return "STRENGTH"
            case .swim: return "SWIM"
            case .yoga: return "YOGA"
            case .hiit: return "HIIT"
            case .workout: return "WORKOUT"
            }
        }

        /// SF Symbol name (all present since iOS 16).
        var glyph: String {
            switch self {
            case .run: return "figure.run"
            case .walk: return "figure.walk"
            case .hike: return "figure.hiking"
            case .paddle: return "oar.2.crossed"
            case .row: return "figure.rower"
            case .bike: return "figure.outdoor.cycle"
            case .strength: return "figure.strengthtraining.traditional"
            case .swim: return "figure.pool.swim"
            case .yoga: return "figure.yoga"
            case .hiit: return "figure.highintensity.intervaltraining"
            case .workout: return "figure.mixed.cardio"
            }
        }
    }

    /// One finished workout, as the chart needs it.
    struct Item: Equatable, Identifiable {
        let id: UUID
        let kind: Kind
        let start: Date
        let end: Date
        var distanceKm: Double?
        var averageHeartRate: Double?
        /// Highest heart rate Health reports for the workout, when it has one.
        var maximumHeartRate: Double? = nil

        var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

        func overlaps(_ other: Item) -> Bool {
            start < other.end && other.start < end
        }
    }

    // MARK: Text

    /// "12 m", "58 m", "1 h 40 m", "2 h". Whole minutes, rounded.
    static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes < 60 { return "\(minutes) m" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) m"
    }

    /// The chip: "RUN 12 m".
    static func label(_ item: Item) -> String {
        "\(item.kind.word) \(durationText(item.duration))"
    }

    static let kilometersPerMile = 1.609344

    /// "1.6 km" or "1.0 mi"; nil when Health has no distance.
    static func distanceText(km: Double?, usesMiles: Bool) -> String? {
        guard let km, km > 0 else { return nil }
        let value = usesMiles ? km / kilometersPerMile : km
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value) + (usesMiles ? " mi" : " km")
    }

    /// The chip while the selected time is inside the workout: "RUN 12 m · 1.0 mi · 152 bpm".
    /// Distance and heart rate are left out when Health has no value.
    static func detail(_ item: Item, usesMiles: Bool) -> String {
        var parts = [label(item)]
        if let distance = distanceText(km: item.distanceKm, usesMiles: usesMiles) { parts.append(distance) }
        if let heart = item.averageHeartRate, heart > 0 { parts.append("\(Int(heart.rounded())) bpm") }
        return parts.joined(separator: " \u{00B7} ")
    }

    // MARK: Items

    /// The finished workouts of one Health read, de-duplicated, oldest first.
    /// A workout with no length, or one that ends after `now`, is left out.
    static func items(from workouts: [HealthShareWorkout], now: Date) -> [Item] {
        deduplicated(
            workouts
                .filter { $0.end > $0.start && $0.end <= now }
                .map {
                    Item(
                        id: $0.uuid,
                        kind: Kind(typeName: $0.typeName),
                        start: $0.start,
                        end: $0.end,
                        distanceKm: $0.distanceKm.flatMap { $0 > 0 ? $0 : nil },
                        averageHeartRate: $0.averageHeartRate.flatMap { $0 > 0 ? $0 : nil },
                        maximumHeartRate: $0.maximumHeartRate.flatMap { $0 > 0 ? $0 : nil }
                    )
                }
        )
    }

    /// Two devices can record the same run. Overlapping windows of the same kind count once: the longer one
    /// is kept, and takes the distance or heart rate of the other only where it has none. Oldest first.
    static func deduplicated(_ items: [Item]) -> [Item] {
        // Longest first, so the one kept is decided before the shorter copies are looked at.
        let ordered = items.sorted {
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.id.uuidString < $1.id.uuidString
        }
        var kept: [Item] = []
        for item in ordered {
            if let index = kept.firstIndex(where: { $0.kind == item.kind && $0.overlaps(item) }) {
                if kept[index].distanceKm == nil { kept[index].distanceKm = item.distanceKm }
                if kept[index].averageHeartRate == nil { kept[index].averageHeartRate = item.averageHeartRate }
                if kept[index].maximumHeartRate == nil { kept[index].maximumHeartRate = item.maximumHeartRate }
            } else {
                kept.append(item)
            }
        }
        return kept.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// The workout the time falls inside (the shortest one, if two kinds overlap), or nil.
    static func item(at date: Date, in items: [Item]) -> Item? {
        items
            .filter { $0.start <= date && date <= $0.end }
            .min { $0.duration < $1.duration }
    }

    // MARK: Position on the chart

    /// One workout clipped to the visible time range.
    struct Band: Equatable {
        let item: Item
        /// 0 at the window's start, 1 at its end.
        let startFraction: Double
        let endFraction: Double
        /// The workout began before the window (no edge line is drawn there).
        let startsBefore: Bool
        /// The workout ended after the window.
        let endsAfter: Bool

        var midFraction: Double { (startFraction + endFraction) / 2 }
    }

    /// The workouts that touch `windowStart ... windowEnd`, clipped to it, in time order.
    static func bands(_ items: [Item], windowStart: Date, windowEnd: Date) -> [Band] {
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        return items.compactMap { item in
            guard item.end > windowStart, item.start < windowEnd, item.end > item.start else { return nil }
            let from = max(item.start, windowStart)
            let to = min(item.end, windowEnd)
            return Band(
                item: item,
                startFraction: from.timeIntervalSince(windowStart) / span,
                endFraction: to.timeIntervalSince(windowStart) / span,
                startsBefore: item.start < windowStart,
                endsAfter: item.end > windowEnd
            )
        }
    }

    /// Where one chip sits: its centre along the chart and which row (0 is the top one).
    struct ChipPlace: Equatable {
        let center: Double
        let row: Int
    }

    static let maximumChipRows = 3

    /// Places one chip per band, centred on the band and kept inside the chart, stepping down a row when it
    /// would run into a chip already placed, into something else on the top row (`blockedTopRow`, the pod
    /// tags) or into a tag on any row (`blockedRows`, the sensor tags). `widths` are the chips' widths, one per band. With every row taken a chip
    /// slides sideways to the nearest free place within `maximumChipSlide`; only when there is none do chips
    /// overlap, on the last row.
    static func chipPlaces(
        bands: [Band],
        widths: [Double],
        chartWidth: Double,
        blockedTopRow: [ClosedRange<Double>] = [],
        blockedRows: [[ClosedRange<Double>]] = [],
        gap: Double = 4,
        edge: Double = 4
    ) -> [ChipPlace] {
        var taken: [[ClosedRange<Double>]] = Array(repeating: [], count: maximumChipRows)
        taken[0] = blockedTopRow
        // Tags already placed on any row (the sensor tags).
        for (row, ranges) in blockedRows.enumerated() where row < maximumChipRows { taken[row] += ranges }
        return bands.enumerated().map { index, band in
            let width = index < widths.count ? widths[index] : 0
            let half = width / 2
            let low = half + edge
            let high = max(low, chartWidth - half - edge)
            let center = min(max(band.midFraction * chartWidth, low), high)
            let range = (center - half - gap) ... (center + half + gap)
            if let row = taken.firstIndex(where: { !$0.contains { $0.overlaps(range) } }) {
                taken[row].append(range)
                return ChipPlace(center: center, row: row)
            }
            // Every row is taken there: slide the chip sideways to the nearest free place beside what is in
            // its way (the first row wins a tie), as long as that is not far from its band.
            var best: ChipPlace?
            for (row, ranges) in taken.enumerated() {
                // Spelled out with explicit types: the one-line flatMap was slow to type-check (about 0.9 s on an
                // Apple-silicon Mac), a risk on the slower Intel build runner.
                let reach: Double = half + gap + 1
                var beside: [Double] = []
                for occupied in ranges {
                    let right: Double = occupied.upperBound + reach
                    let left: Double = occupied.lowerBound - reach
                    beside.append(right)
                    beside.append(left)
                }
                for candidate in beside where candidate >= low && candidate <= high {
                    let slid = (candidate - half - gap) ... (candidate + half + gap)
                    guard abs(candidate - center) <= maximumChipSlide,
                          !ranges.contains(where: { $0.overlaps(slid) }) else { continue }
                    if abs(candidate - center) < abs((best?.center ?? .infinity) - center) {
                        best = ChipPlace(center: candidate, row: row)
                    }
                }
            }
            let place = best ?? ChipPlace(center: center, row: maximumChipRows - 1)
            taken[place.row].append((place.center - half - gap) ... (place.center + half + gap))
            return place
        }
    }

    /// A chip that finds every row taken may slide this far (points) from the middle of its band.
    static let maximumChipSlide = 80.0
}

// MARK: - Heart rate in a workout (display only, pure)

extension WorkoutMarkers {
    /// One heart-rate value at a time, beats per minute.
    struct HeartPoint: Equatable {
        let date: Date
        let bpm: Double
    }

    /// The heart rate of one workout, reduced to what the chart draws: at most `maximumTracePoints` points in
    /// time order.
    struct HeartTrace: Equatable {
        let points: [HeartPoint]

        var isEmpty: Bool { points.isEmpty }

        var average: Double? {
            points.isEmpty ? nil : points.reduce(0) { $0 + $1.bpm } / Double(points.count)
        }

        var maximum: Double? { points.map(\.bpm).max() }

        /// The heart rate at a time inside the trace, between the two points around it. Nil outside the trace
        /// and across a hole of more than `maximumGap` (the watch was not reading).
        func bpm(at date: Date, maximumGap: TimeInterval = 5 * 60) -> Double? {
            guard let first = points.first, let last = points.last, date >= first.date, date <= last.date else {
                return nil
            }
            guard let upper = points.firstIndex(where: { $0.date >= date }) else { return nil }
            if upper == 0 { return first.bpm }
            let before = points[upper - 1]
            let after = points[upper]
            let span = after.date.timeIntervalSince(before.date)
            guard span > 0 else { return after.bpm }
            guard span <= maximumGap else { return nil }
            let share = date.timeIntervalSince(before.date) / span
            return before.bpm + (after.bpm - before.bpm) * share
        }
    }

    static let maximumTracePoints = 60

    /// Length of one bucket when a workout is cut into at most `maximumTracePoints` of them. Whole seconds,
    /// never under 5.
    static func traceBucketSeconds(duration: TimeInterval, maximumPoints: Int = maximumTracePoints) -> Int {
        max(5, Int((max(0, duration) / Double(max(1, maximumPoints))).rounded(.up)))
    }

    /// Samples between `start` and `end` reduced to at most `maximumPoints` bucket means. Buckets are equal
    /// stretches of the workout; one with no sample gives no point; each point sits at the mean time of its
    /// samples. Samples outside the workout, and values that are not a heart rate, are dropped.
    static func heartTrace(
        samples: [HeartPoint],
        start: Date,
        end: Date,
        maximumPoints: Int = maximumTracePoints
    ) -> HeartTrace {
        let duration = end.timeIntervalSince(start)
        guard duration > 0, maximumPoints > 0 else { return HeartTrace(points: []) }
        let width = duration / Double(maximumPoints)
        var sums = Array(repeating: (bpm: 0.0, offset: 0.0, hits: 0), count: maximumPoints)
        for sample in samples where sample.bpm > 20 && sample.bpm < 260 {
            let offset = sample.date.timeIntervalSince(start)
            guard offset >= 0, offset <= duration else { continue }
            let index = min(maximumPoints - 1, Int(offset / width))
            sums[index].bpm += sample.bpm
            sums[index].offset += offset
            sums[index].hits += 1
        }
        return HeartTrace(points: sums.compactMap { bucket in
            guard bucket.hits > 0 else { return nil }
            let count = Double(bucket.hits)
            return HeartPoint(date: start.addingTimeInterval(bucket.offset / count), bpm: bucket.bpm / count)
        })
    }

    // MARK: Where the trace sits

    /// The heart-rate line has its own hidden scale: `traceFloorShare` of the maximum heart rate at the bottom
    /// of its strip, the maximum at the top. The strip is the part of the glucose pane from `traceStripTop` to
    /// `traceStripBottom` (shares of the pane's height, measured from its top): under the three chip rows, above
    /// the middle of the pane.
    static let traceFloorShare = 0.4
    static let traceStripTop = 0.27
    static let traceStripBottom = 0.49

    /// 0 at the bottom of the strip, 1 at its top. Values outside the scale are held at the edge.
    static func traceLevel(bpm: Double, maximumHeartRate: Int) -> Double {
        let top = Double(max(1, maximumHeartRate))
        let floor = top * traceFloorShare
        return min(1, max(0, (bpm - floor) / (top - floor)))
    }

    /// Distance from the top of the glucose pane, as a share of its height.
    static func traceY(bpm: Double, maximumHeartRate: Int) -> Double {
        traceStripBottom - traceLevel(bpm: bpm, maximumHeartRate: maximumHeartRate) * (traceStripBottom - traceStripTop)
    }

    // MARK: Chip text with heart rate

    /// The chip in two parts, so the heart between them can be drawn in red.
    struct ChipText: Equatable {
        /// "RUN 12 m", or "RUN 12 m · 1.0 mi" while scrubbing inside the workout.
        let lead: String
        /// "152 Z4", or "152 Z4 · max 171 · now 160" while scrubbing. Nil when there is no heart rate.
        let heart: String?

        /// The whole chip as one line, with a heart sign where the glyph is drawn.
        var flat: String {
            guard let heart else { return lead }
            return lead + " \u{00B7} \u{2665} " + heart
        }
    }

    /// The chip for one workout. Average and maximum come from the workout itself, or from its trace when
    /// Health gave the workout none. `selected` is the scrubbed time when it is inside the workout.
    static func chip(
        _ item: Item,
        trace: HeartTrace?,
        maximumHeartRate: Int,
        zoneBounds: [Int]? = nil,
        selected: Date?,
        usesMiles: Bool
    ) -> ChipText {
        var lead = label(item)
        if selected != nil, let distance = distanceText(km: item.distanceKm, usesMiles: usesMiles) {
            lead += " \u{00B7} " + distance
        }
        guard let average = item.averageHeartRate ?? trace?.average, average > 0 else {
            return ChipText(lead: lead, heart: nil)
        }
        // The user's own zone boundaries when set; otherwise the percent-of-maximum ones.
        let bounds = zoneBounds.flatMap { HeartZones.isValid($0) ? $0 : nil }
            ?? HeartZones.bounds(maximumHeartRate: maximumHeartRate)
        var heart = "\(Int(average.rounded())) Z\(HeartZones.zone(bpm: average, bounds: bounds))"
        if let selected {
            if let top = item.maximumHeartRate ?? trace?.maximum, top > 0 {
                heart += " \u{00B7} max \(Int(top.rounded()))"
            }
            if let now = trace?.bpm(at: selected) {
                heart += " \u{00B7} now \(Int(now.rounded()))"
            }
        }
        return ChipText(lead: lead, heart: heart)
    }
}

// MARK: - Heart-rate zones (display only, pure)

/// Five zones by share of the maximum heart rate: Z1 under 60%, Z2 60 to 70, Z3 70 to 80, Z4 80 to 90,
/// Z5 90 and over. The maximum is typed by the user or, on "Auto", the highest heart rate Health reports in
/// the workouts of the last 90 days.
enum HeartZones {
    /// Where Z2, Z3, Z4 and Z5 begin, in percent of the maximum.
    static let percents = [60, 70, 80, 90]

    /// What the user may type.
    static let settingRange = 120 ... 220
    /// Auto never goes outside this.
    static let autoRange = 150 ... 210
    /// Auto with no workout heart rate on file.
    static let autoFallback = 180
    static let autoWindow: TimeInterval = 90 * 24 * 60 * 60
    static let autoRefreshInterval: TimeInterval = 24 * 60 * 60

    /// The first whole heart rate of Z2, Z3, Z4 and Z5.
    static func bounds(maximumHeartRate: Int) -> [Int] {
        // Whole-number arithmetic (rounded up), so 60% of 200 is exactly 120.
        percents.map { (max(0, maximumHeartRate) * $0 + 99) / 100 }
    }

    /// 1 to 5. The heart rate is rounded to a whole beat first, so the zone always agrees with the number shown.
    static func zone(bpm: Double, maximumHeartRate: Int) -> Int {
        zone(bpm: bpm, bounds: bounds(maximumHeartRate: maximumHeartRate))
    }

    /// 1 to 5, from the first whole heart rate of Z2, Z3, Z4 and Z5.
    static func zone(bpm: Double, bounds: [Int]) -> Int {
        let whole = Int(bpm.rounded())
        return 1 + bounds.filter { whole >= $0 }.count
    }

    // MARK: Zone boundaries typed by the user or worked out from the resting heart rate

    /// What a boundary may be, in beats per minute.
    static let boundRange = 60 ... 230
    /// What a resting heart rate read from Health may be to be used.
    static let restingRange = 30 ... 110
    /// Where Z2, Z3, Z4 and Z5 begin, in percent of the heart-rate reserve (maximum minus resting), for
    /// "From resting heart rate". The common 60/70/80/90 split; Apple does not publish the one watchOS uses.
    static let reservePercents = [60, 70, 80, 90]

    /// Where the boundaries in use came from, as reported in the settings snapshot.
    enum ZoneSource: String, Equatable {
        /// Percent of the maximum heart rate (nothing stored).
        case percent
        /// Typed by the user.
        case custom
        /// Filled by "From resting heart rate".
        case resting
    }

    struct Zones: Equatable {
        let bounds: [Int]
        let source: ZoneSource
    }

    /// Four boundaries, each inside `boundRange`, strictly increasing.
    static func isValid(_ bounds: [Int]) -> Bool {
        bounds.count == 4 && bounds.allSatisfy(boundRange.contains)
            && zip(bounds, bounds.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// The boundaries by heart-rate reserve: resting + percent of (maximum - resting), rounded up like the
    /// percent-of-maximum ones. Nil when the two numbers cannot give four valid boundaries.
    static func restingBounds(resting: Int, maximumHeartRate: Int) -> [Int]? {
        guard restingRange.contains(resting), maximumHeartRate > resting else { return nil }
        let reserve = maximumHeartRate - resting
        let bounds = reservePercents.map { resting + (reserve * $0 + 99) / 100 }
        return isValid(bounds) ? bounds : nil
    }

    /// The whole-number mean of the daily resting heart rates Health returned; nil when there are none.
    static func restingAverage(_ daily: [Double]) -> Int? {
        let usable = daily.filter { $0.isFinite && $0 > 0 }
        guard !usable.isEmpty else { return nil }
        return Int((usable.reduce(0, +) / Double(usable.count)).rounded())
    }

    /// The boundaries in use: the stored ones when they are valid, otherwise percent of the maximum.
    static func zonesInUse(stored: [Int]?, storedSource: String?, maximumHeartRate: Int) -> Zones {
        if let stored, isValid(stored) {
            return Zones(bounds: stored, source: storedSource == ZoneSource.resting.rawValue ? .resting : .custom)
        }
        return Zones(bounds: bounds(maximumHeartRate: maximumHeartRate), source: .percent)
    }

    enum TypedBounds: Equatable {
        case value([Int])
        /// Not four whole numbers from 60 to 230, each higher than the one before.
        case invalid
    }

    static func typedBounds(_ texts: [String]) -> TypedBounds {
        let numbers = texts.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard texts.count == 4, numbers.count == 4, isValid(numbers) else { return .invalid }
        return .value(numbers)
    }

    /// "111,130,148,167" and back. Anything that is not four whole numbers decodes to nil.
    static func encode(_ bounds: [Int]) -> String {
        bounds.map(String.init).joined(separator: ",")
    }

    static func decode(_ text: String) -> [Int]? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4, !parts.contains(nil) else { return nil }
        return parts.compactMap { $0 }
    }

    static func rangeTexts(bounds: [Int]) -> [String] {
        guard bounds.count == 4 else { return [] }
        return (1 ... 5).map { zone in
            switch zone {
            case 1: return "Z1 under \(bounds[0])"
            case 5: return "Z5 \(bounds[3])+"
            default: return "Z\(zone) \(bounds[zone - 2])-\(bounds[zone - 1] - 1)"
            }
        }
    }

    /// "Z1 under 111", "Z2 111-129", "Z3 130-147", "Z4 148-166", "Z5 167+".
    static func rangeTexts(maximumHeartRate: Int) -> [String] {
        rangeTexts(bounds: bounds(maximumHeartRate: maximumHeartRate))
    }

    /// The Auto value from the highest heart rate of each workout: the highest of them, held inside
    /// `autoRange`; `autoFallback` when no workout has one.
    static func autoMaximum(workoutMaximums: [Double]) -> Int {
        guard let top = workoutMaximums.filter({ $0 > 0 }).max() else { return autoFallback }
        return min(autoRange.upperBound, max(autoRange.lowerBound, Int(top.rounded())))
    }

    enum Source: String, Equatable {
        case auto
        case set
    }

    struct InUse: Equatable {
        let value: Int
        let source: Source
    }

    /// The maximum in use. `stored` is what the user typed (0 or out of range: Auto); `auto` is the last
    /// Auto value worked out (0: none yet).
    static func inUse(stored: Int, auto: Int) -> InUse {
        if settingRange.contains(stored) { return InUse(value: stored, source: .set) }
        return InUse(value: autoRange.contains(auto) ? auto : autoFallback, source: .auto)
    }

    enum Typed: Equatable {
        /// Empty field.
        case auto
        case value(Int)
        /// Not a whole number from 120 to 220: the stored setting is left as it was.
        case invalid
    }

    static func typed(_ text: String) -> Typed {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .auto }
        guard let number = Int(trimmed), settingRange.contains(number) else { return .invalid }
        return .value(number)
    }

    /// The line under the setting that says which value is in use and where it came from.
    static func inUseLine(_ inUse: InUse, autoKnown: Bool) -> String {
        switch inUse.source {
        case .set: return "In use: \(inUse.value) (your number)."
        case .auto:
            return autoKnown
                ? "In use: \(inUse.value) (Auto: the highest heart rate in your workouts of the last 90 days, "
                + "kept between \(autoRange.lowerBound) and \(autoRange.upperBound))."
                : "In use: \(inUse.value) (Auto: no workout heart rate read yet)."
        }
    }
}

/// Where the maximum heart rate is kept. UserDefaults; display only.
enum HeartZoneSettings {
    /// What the user typed, 120 to 220. Missing or 0: Auto.
    static let storedKey = "bryan.health.maxHeartRate"
    /// The last Auto value and when it was worked out (state, not a setting).
    static let autoValueKey = "bryan.health.maxHeartRate.auto"
    static let autoDateKey = "bryan.health.maxHeartRate.autoAt"

    static func inUse(defaults: UserDefaults = .standard) -> HeartZones.InUse {
        HeartZones.inUse(stored: defaults.integer(forKey: storedKey), auto: defaults.integer(forKey: autoValueKey))
    }

    /// The four zone boundaries as text ("111,130,148,167") when the user typed them or filled them from the
    /// resting heart rate. Missing or empty: percent of the maximum heart rate.
    static let zonesKey = "bryan.health.heartZones"
    /// "custom" or "resting"; only read while `zonesKey` holds valid boundaries.
    static let zonesSourceKey = "bryan.health.heartZones.source"

    /// The boundaries the chart's zone labels use.
    static func zones(defaults: UserDefaults = .standard) -> HeartZones.Zones {
        HeartZones.zonesInUse(
            stored: HeartZones.decode(defaults.string(forKey: zonesKey) ?? ""),
            storedSource: defaults.string(forKey: zonesSourceKey),
            maximumHeartRate: inUse(defaults: defaults).value
        )
    }

    /// Stores boundaries that pass `HeartZones.isValid`; anything else is refused and nothing changes.
    @discardableResult static func storeZones(
        _ bounds: [Int],
        source: HeartZones.ZoneSource,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard HeartZones.isValid(bounds), source != .percent else { return false }
        defaults.set(HeartZones.encode(bounds), forKey: zonesKey)
        defaults.set(source.rawValue, forKey: zonesSourceKey)
        return true
    }

    /// Back to percent of the maximum heart rate.
    static func clearZones(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: zonesKey)
        defaults.removeObject(forKey: zonesSourceKey)
    }

    /// Auto is in use and its value is missing or over a day old.
    static func autoIsDue(defaults: UserDefaults = .standard, now: Date) -> Bool {
        guard inUse(defaults: defaults).source == .auto else { return false }
        guard defaults.integer(forKey: autoValueKey) > 0,
              let last = defaults.object(forKey: autoDateKey) as? Date else { return true }
        let elapsed = now.timeIntervalSince(last)
        // A clock that went backwards must not hold the value for good.
        return elapsed < 0 || elapsed >= HeartZones.autoRefreshInterval
    }

    static func storeAuto(_ value: Int, defaults: UserDefaults = .standard, now: Date) {
        // An equal value is not written again, so nothing that watches the key is woken for it.
        if defaults.integer(forKey: autoValueKey) != value { defaults.set(value, forKey: autoValueKey) }
        defaults.set(now, forKey: autoDateKey)
    }
}
