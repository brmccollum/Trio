import Foundation

// "Sleep on chart": the pure part. Display only.
//
// Sleep periods already read from Apple Health and collapsed (see `HealthShareCollapser.sleepPeriods`) are
// reduced here to what the Home chart draws: one item per night or nap, a short label, and where its band
// falls in the visible time range. Nothing in this file touches HealthKit, the network, settings, the pump,
// the CGM or the algorithm, and nothing in it reads the clock: the caller passes `now`.

enum SleepMarkers {
    enum Kind: String, Equatable {
        /// Asleep stages were recorded, three hours or more of them.
        case sleep
        /// Asleep stages were recorded, under three hours of them.
        case nap
        /// No asleep stage was recorded: the minutes are time in bed.
        case inBed

        var word: String {
            switch self {
            case .sleep: return "Sleep"
            case .nap: return "Nap"
            case .inBed: return "In bed"
            }
        }
    }

    /// Under this many minutes asleep a period is a nap.
    static let napLimitMinutes = 180

    /// One night or nap, as the chart needs it.
    struct Item: Equatable, Identifiable {
        let start: Date
        let end: Date
        /// Minutes asleep (minutes in bed for `.inBed`).
        let minutes: Int
        let kind: Kind

        /// Stable across reads of the same period: its start, to the second.
        var id: Int { Int(start.timeIntervalSince1970.rounded()) }

        var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

        func overlaps(_ other: Item) -> Bool {
            start < other.end && other.start < end
        }
    }

    // MARK: Text

    /// "48 min", "1 h 16 min", "5 h 21 min", "8 h". Never negative.
    static func durationText(minutes: Int) -> String {
        let whole = max(0, minutes)
        if whole < 60 { return "\(whole) min" }
        let rest = whole % 60
        return rest == 0 ? "\(whole / 60) h" : "\(whole / 60) h \(rest) min"
    }

    /// "Sleep 5 h 21 min", "Nap 1 h 16 min", "In bed 6 h 2 min".
    static func label(_ item: Item) -> String {
        "\(item.kind.word) \(durationText(minutes: item.minutes))"
    }

    /// "11:42 pm". Fixed format, so the text does not depend on the phone's locale.
    static func timeText(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date).lowercased()
    }

    /// The chip while the selected time is inside the period: "Sleep 5 h 21 min · 11:42 pm-6:10 am".
    /// The times are those of the whole period, not of the part in view.
    static func detail(_ item: Item, timeZone: TimeZone = .current) -> String {
        label(item) + " \u{00B7} " + timeText(item.start, timeZone: timeZone) + "-"
            + timeText(item.end, timeZone: timeZone)
    }

    // MARK: Items

    static func kind(source: HealthShareSleepPeriod.Source, minutes: Int) -> Kind {
        switch source {
        case .inBed: return .inBed
        case .asleep: return minutes < napLimitMinutes ? .nap : .sleep
        }
    }

    /// The periods of one Health read as chart items, oldest first.
    ///
    /// A period with no length, or one that starts at or after `now`, is left out. A period that ends after
    /// `now` is cut at `now` (and its minutes can then be no more than what is left). Where two periods
    /// overlap, one is kept: see `deduplicated`.
    static func items(from periods: [HealthShareSleepPeriod], now: Date) -> [Item] {
        var items: [Item] = []
        for period in periods {
            let end = min(period.end, now)
            guard end > period.start else { continue }
            let length = Int((end.timeIntervalSince(period.start) / 60).rounded())
            let minutes = min(max(0, period.asleepMinutes), length)
            items.append(Item(
                start: period.start,
                end: end,
                minutes: minutes,
                kind: kind(source: period.source, minutes: minutes)
            ))
        }
        return deduplicated(items)
    }

    /// Overlapping periods count once. Kept: one with asleep stages before one that is only time in bed, then
    /// the one with more minutes, then the earlier one. Oldest first.
    static func deduplicated(_ items: [Item]) -> [Item] {
        let ordered = items.sorted { first, second in
            let firstInBed = first.kind == .inBed
            let secondInBed = second.kind == .inBed
            if firstInBed != secondInBed { return secondInBed }
            if first.minutes != second.minutes { return first.minutes > second.minutes }
            if first.start != second.start { return first.start < second.start }
            return first.end < second.end
        }
        var kept: [Item] = []
        for item in ordered where !kept.contains(where: { $0.overlaps(item) }) {
            kept.append(item)
        }
        return kept.sorted { $0.start < $1.start }
    }

    /// The period the time falls inside, or nil.
    static func item(at date: Date, in items: [Item]) -> Item? {
        items.first { $0.start <= date && date <= $0.end }
    }

    // MARK: Position on the chart

    /// One period clipped to the visible time range.
    struct Band: Equatable {
        let item: Item
        /// The part of the period that is in view.
        let start: Date
        let end: Date
        /// 0 at the window's start, 1 at its end.
        let startFraction: Double
        let endFraction: Double
        /// The period began before the window.
        let startsBefore: Bool
        /// The period ended after the window.
        let endsAfter: Bool

        var midFraction: Double { (startFraction + endFraction) / 2 }
        var minutes: Int { item.minutes }
        var label: String { SleepMarkers.label(item) }
    }

    /// The items that touch `windowStart ... windowEnd`, clipped to it, in time order.
    static func bands(_ items: [Item], windowStart: Date, windowEnd: Date) -> [Band] {
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        var bands: [Band] = []
        for item in items {
            guard item.end > windowStart, item.start < windowEnd, item.end > item.start else { continue }
            let from = max(item.start, windowStart)
            let to = min(item.end, windowEnd)
            bands.append(Band(
                item: item,
                start: from,
                end: to,
                startFraction: from.timeIntervalSince(windowStart) / span,
                endFraction: to.timeIntervalSince(windowStart) / span,
                startsBefore: item.start < windowStart,
                endsAfter: item.end > windowEnd
            ))
        }
        return bands
    }

    /// Straight from collapsed periods to the bands of a visible time range.
    static func bands(
        from periods: [HealthShareSleepPeriod],
        windowStart: Date,
        windowEnd: Date,
        now: Date
    ) -> [Band] {
        bands(items(from: periods, now: now), windowStart: windowStart, windowEnd: windowEnd)
    }

    /// Where the chip of a band sits along the chart: centred on the part in view, kept inside the chart.
    static func chipCenter(_ band: Band, width: Double, chartWidth: Double, edge: Double = 4) -> Double {
        let low = width / 2 + edge
        let high = max(low, chartWidth - width / 2 - edge)
        return min(max(band.midFraction * chartWidth, low), high)
    }
}
