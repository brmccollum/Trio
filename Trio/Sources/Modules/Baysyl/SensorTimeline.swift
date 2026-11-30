import Foundation

// "Sensor changes on the chart": the pure part. Display only.
//
// The CGM manager the app already holds knows when the sensor session began and when it is due to end (for a
// Dexcom G7: 10 days after the start, plus the 12-hour grace period). From those two times: a rule and a tag
// on the Home chart where the sensor was changed, one where it ends, and a faint shade over the warm-up.
// Nothing in this file talks to the sensor, the network, settings, the pump or the algorithm.

enum SensorTimeline {
    /// One sensor session, as the CGM manager reports it.
    struct Session: Equatable {
        /// The sensor was started.
        let start: Date
        /// The session's last moment (grace period included when the manager knows one). Nil when unknown.
        var ends: Date?
        /// Readings begin here. Nil when the manager reports no warm-up.
        var warmupEnds: Date?
    }

    enum Kind: Equatable {
        case changed
        case ends

        var label: String {
            switch self {
            case .changed: return "SENSOR CHANGED"
            case .ends: return "SENSOR ENDS"
            }
        }
    }

    struct Marker: Equatable {
        let kind: Kind
        let date: Date
        /// 0 at the window's start, 1 at its end.
        let fraction: Double
    }

    /// The markers inside `windowStart ... windowEnd`, in time order. Empty with no session (a CGM that
    /// reports no start, or none at all) and for an empty window. An end at or before the start is ignored.
    static func markers(session: Session?, windowStart: Date, windowEnd: Date) -> [Marker] {
        guard let session else { return [] }
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        var all: [(Kind, Date)] = [(.changed, session.start)]
        if let ends = session.ends, ends > session.start { all.append((.ends, ends)) }
        return all.compactMap { kind, date in
            guard date >= windowStart, date <= windowEnd else { return nil }
            return Marker(kind: kind, date: date, fraction: date.timeIntervalSince(windowStart) / span)
        }
    }

    /// A warm-up longer than this is not believed (and not drawn).
    static let longestWarmup: TimeInterval = 3 * 60 * 60

    /// The warm-up clipped to the window, as fractions of it. Nil with no warm-up, or none of it in view.
    static func warmup(session: Session?, windowStart: Date, windowEnd: Date) -> ClosedRange<Double>? {
        guard let session, let warmupEnds = session.warmupEnds else { return nil }
        let span = windowEnd.timeIntervalSince(windowStart)
        let length = warmupEnds.timeIntervalSince(session.start)
        guard span > 0, length > 0, length <= longestWarmup else { return nil }
        guard warmupEnds > windowStart, session.start < windowEnd else { return nil }
        let from = max(session.start, windowStart).timeIntervalSince(windowStart) / span
        let to = min(warmupEnds, windowEnd).timeIntervalSince(windowStart) / span
        return from ... to
    }

    // MARK: Tags

    /// Where one tag sits: its centre along the chart and which row (0 is the top one, the pod tags' row).
    struct TagPlace: Equatable {
        let center: Double
        let row: Int

        func range(width: Double) -> ClosedRange<Double> { (center - width / 2) ... (center + width / 2) }
    }

    /// A tag sits beside its rule, like a pod tag: to the right of it, or to the left near the right edge,
    /// and always whole inside the chart.
    static func tagCenter(ruleX: Double, width: Double, chartWidth: Double, edge: Double = 4) -> Double {
        let offset = width / 2 + 6
        let wanted = ruleX > chartWidth - width - 12 ? ruleX - offset : ruleX + offset
        let low = width / 2 + edge
        return min(max(wanted, low), max(low, chartWidth - width / 2 - edge))
    }

    /// One place per marker. A tag steps down a row when it would run into something on the top row
    /// (`blockedTopRow`, the pod tags) or into a sensor tag already placed. Same rows as the workout chips
    /// (`WorkoutMarkers.maximumChipRows`), which are placed after these and step around them.
    static func tagPlaces(
        markers: [Marker],
        width: Double,
        chartWidth: Double,
        blockedTopRow: [ClosedRange<Double>] = [],
        gap: Double = 4
    ) -> [TagPlace] {
        var taken: [[ClosedRange<Double>]] = Array(repeating: [], count: WorkoutMarkers.maximumChipRows)
        taken[0] = blockedTopRow
        return markers.map { marker in
            let center = tagCenter(ruleX: marker.fraction * chartWidth, width: width, chartWidth: chartWidth)
            let range = (center - width / 2 - gap) ... (center + width / 2 + gap)
            let row = taken.firstIndex { !$0.contains { $0.overlaps(range) } } ?? (taken.count - 1)
            taken[row].append(range)
            return TagPlace(center: center, row: row)
        }
    }

    /// The tags as rows of taken stretches, for whatever is placed after them.
    static func takenRows(_ places: [TagPlace], width: Double) -> [[ClosedRange<Double>]] {
        var rows: [[ClosedRange<Double>]] = Array(repeating: [], count: WorkoutMarkers.maximumChipRows)
        for place in places where rows.indices.contains(place.row) {
            rows[place.row].append(place.range(width: width))
        }
        return rows
    }

    // MARK: Reporting (once per sensor)

    /// The start some CGM managers report is worked out again from the transmitter's clock on every reading
    /// and can move by a second or two. A session counts as new only when its start or end moved by more
    /// than this, so the reported times change once per sensor.
    static let reportTolerance: TimeInterval = 5 * 60

    static func isNew(_ session: Session?, comparedTo stored: Session?) -> Bool {
        func moved(_ a: Date?, _ b: Date?) -> Bool {
            switch (a, b) {
            case (nil, nil): return false
            case let (a?, b?): return abs(a.timeIntervalSince(b)) > reportTolerance
            default: return true
            }
        }
        return moved(session?.start, stored?.start) || moved(session?.ends, stored?.ends)
    }
}

/// The sensor session last seen, kept in UserDefaults so the settings snapshot can report it without asking
/// the CGM manager. State, not a setting. Written only when a new session is seen (once per sensor).
enum SensorSessionStore {
    static let startKey = "bryan.sensor.startedAt"
    static let endKey = "bryan.sensor.endsAt"

    static func load(from defaults: UserDefaults = .standard) -> SensorTimeline.Session? {
        guard let start = defaults.object(forKey: startKey) as? Date else { return nil }
        return SensorTimeline.Session(start: start, ends: defaults.object(forKey: endKey) as? Date)
    }

    /// True when something was written.
    @discardableResult static func record(_ session: SensorTimeline.Session?, in defaults: UserDefaults = .standard) -> Bool {
        // No session (no CGM yet, a CGM that reports none): what was last seen stays, so a manager that is
        // not ready for a moment does not clear and re-send it.
        guard let session, SensorTimeline.isNew(session, comparedTo: load(from: defaults)) else { return false }
        defaults.set(session.start, forKey: startKey)
        if let ends = session.ends { defaults.set(ends, forKey: endKey) } else { defaults.removeObject(forKey: endKey) }
        return true
    }
}
