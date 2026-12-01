import Foundation
import SwiftUI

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
        /// The sensor's nominal life is over here and the grace period runs from here to `ends` (Dexcom G7).
        /// Nil when the manager reports no grace period.
        var graceBegins: Date? = nil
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
    static let graceKey = "bryan.sensor.graceAt"

    static func load(from defaults: UserDefaults = .standard) -> SensorTimeline.Session? {
        guard let start = defaults.object(forKey: startKey) as? Date else { return nil }
        return SensorTimeline.Session(
            start: start,
            ends: defaults.object(forKey: endKey) as? Date,
            graceBegins: defaults.object(forKey: graceKey) as? Date
        )
    }

    /// True when something was written.
    @discardableResult static func record(_ session: SensorTimeline.Session?, in defaults: UserDefaults = .standard) -> Bool {
        // No session (no CGM yet, a CGM that reports none): what was last seen stays, so a manager that is
        // not ready for a moment does not clear and re-send it.
        guard let session else { return false }
        let stored = load(from: defaults)
        guard SensorTimeline.isNew(session, comparedTo: stored) else {
            // Same sensor: only the start of the grace period is filled in when it was not known before
            // (a session stored by a build that did not keep it).
            if let grace = session.graceBegins, stored?.graceBegins == nil {
                defaults.set(grace, forKey: graceKey)
                return true
            }
            return false
        }
        defaults.set(session.start, forKey: startKey)
        if let grace = session.graceBegins { defaults.set(grace, forKey: graceKey) }
        else { defaults.removeObject(forKey: graceKey) }
        if let ends = session.ends { defaults.set(ends, forKey: endKey) } else { defaults.removeObject(forKey: endKey) }
        return true
    }
}

// MARK: - Sensor life readout (display only)

/// "Sensor life": how long the CGM sensor session has left, as a short line and eight binary digits.
/// Pure: two times in, text out. Nothing here talks to the sensor or is read by anything that doses.
enum SensorLife {
    enum Phase: String, Equatable {
        /// A day or more left.
        case normal
        /// Under 24 hours.
        case soon
        /// Under 6 hours.
        case urgent
        /// Past the nominal end, inside the grace period.
        case grace
        case ended
    }

    static let soonBelow: TimeInterval = 24 * 60 * 60
    static let urgentBelow: TimeInterval = 6 * 60 * 60
    /// With more than this left the readout is drawn calm (dimmer); it brightens below it.
    static let calmAbove: TimeInterval = 48 * 60 * 60

    struct Readout: Equatable {
        let phase: Phase
        /// "SENSOR" or "GRACE".
        let label: String
        /// "37h", "42m" or "ENDED".
        let value: String
        /// Whole hours left in the phase shown (to the nominal end, or to the end of the grace period);
        /// 0 under an hour and after the end.
        let hours: Int
        /// `hours` as eight binary digits, most significant first ("00100101" for 37). Over 255: all ones.
        let bits: String
        /// More than `calmAbove` left.
        let calm: Bool

        /// "SENSOR 37h".
        var line: String { label + " " + value }
        /// The theme-off form: "Sensor 37 h", "Sensor 42 min", "Sensor grace 9 h", "Sensor ended".
        var plain: String {
            if phase == .ended { return "Sensor ended" }
            let number = String(value.dropLast())
            let unit = value.hasSuffix("h") ? " h" : " min"
            return (phase == .grace ? "Sensor grace " : "Sensor ") + number + unit
        }
    }

    static func bits(hours: Int) -> String {
        let capped = min(max(hours, 0), 255)
        let text = String(capped, radix: 2)
        return String(repeating: "0", count: 8 - text.count) + text
    }

    /// "37h" for an hour or more (rounded down), "42m" under an hour (rounded down, never "0m").
    static func amount(_ seconds: TimeInterval) -> (text: String, hours: Int) {
        let hours = Int(seconds / 3600)
        if hours >= 1 { return ("\(hours)h", hours) }
        return ("\(max(1, Int(seconds / 60)))m", 0)
    }

    /// Nil with no session or no end time (a CGM that reports none): nothing is shown.
    static func readout(session: SensorTimeline.Session?, now: Date) -> Readout? {
        guard let session, let ends = session.ends, ends > session.start else { return nil }
        if now >= ends {
            return Readout(phase: .ended, label: "SENSOR", value: "ENDED", hours: 0, bits: bits(hours: 0), calm: false)
        }
        // A grace start outside the session is not believed.
        let grace = session.graceBegins.flatMap { $0 > session.start && $0 < ends ? $0 : nil }
        if let grace, now >= grace {
            let left = amount(ends.timeIntervalSince(now))
            return Readout(
                phase: .grace, label: "GRACE", value: left.text, hours: left.hours, bits: bits(hours: left.hours),
                calm: false
            )
        }
        let seconds = (grace ?? ends).timeIntervalSince(now)
        let left = amount(seconds)
        let phase: Phase = seconds < urgentBelow ? .urgent : (seconds < soonBelow ? .soon : .normal)
        return Readout(
            phase: phase, label: "SENSOR", value: left.text, hours: left.hours, bits: bits(hours: left.hours),
            calm: seconds > calmAbove
        )
    }

    /// How strongly one binary digit is drawn, 0...1: a set bit is bright; an unset bit is dim, and the unset
    /// bits above the highest set one (the hours already used up) are dimmer still.
    static func bitOpacity(bits: String, index: Int) -> Double {
        let digits = Array(bits)
        guard digits.indices.contains(index) else { return 0 }
        if digits[index] == "1" { return 1 }
        let firstSet = digits.firstIndex(of: "1") ?? digits.count
        return index < firstSet ? 0.16 : 0.34
    }

    /// The readout is shown: the switch is on (a missing value means on) and safe mode is off.
    static func isOn(defaults: UserDefaults, safeMode: Bool) -> Bool {
        BaysylAddOns.isOn(key: BaysylAddOns.sensorLifeKey, defaults: defaults, safeMode: safeMode)
    }
}

/// The readout on Home. Static: it is drawn again once a minute and nothing in it moves, except the one short
/// glitch the theme already has when the hour changes (not with Reduce Motion or Low Power Mode, see
/// `OffworldGlitch`). Not a control: taps pass through.
struct BaysylSensorLifeReadout: View {
    let session: SensorTimeline.Session?

    /// Watched so the line appears and goes the moment the switch is changed.
    @AppStorage(BaysylAddOns.sensorLifeKey) private var switchOn = true

    /// Matrix green.
    static let green = Color(red: 0.22, green: 1.0, blue: 0.49)
    static let red = Color(red: 1.0, green: 0.23, blue: 0.30)

    static func color(_ phase: SensorLife.Phase) -> Color {
        switch phase {
        case .normal: return green
        case .soon: return OffworldTheme.Swatch.amber.color
        case .ended,
             .grace,
             .urgent: return red
        }
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            if switchOn, let readout = SensorLife.readout(session: session, now: context.date) {
                content(readout)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func content(_ readout: SensorLife.Readout) -> some View {
        if OffworldTheme.isEnabled {
            let color = Self.color(readout.phase)
            let strength = readout.calm ? 0.7 : 1.0
            let frame = OffworldLiveCutShape(cut: 4)
            HStack(spacing: 6) {
                // The label in the header's own caption style (tan, small, tracked), like "INSULIN ON BOARD".
                Text(verbatim: readout.label)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(OffworldTheme.Swatch.muted.color)
                // Only the value and the bits carry the life colour.
                Text(verbatim: readout.value)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(color.opacity(strength))
                    .shadow(color: color.opacity(0.75 * strength), radius: 3.5)
                    // One short glitch when the value changes; never on appearing, never repeating.
                    .offworldGlitch(trigger: readout.value, repeats: false)
                cells(readout, color: color, strength: strength)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 1.5)
            .background(frame.fill(OffworldTheme.Swatch.panel.color.opacity(0.55)))
            .overlay(frame.strokeBorder(OffworldTheme.brassRim, lineWidth: 0.75).opacity(0.85))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: readout.plain))
        } else {
            Text(verbatim: readout.plain)
                .font(.caption2)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    /// Eight small cells: a set bit glows, an unset one is a faint outline (fainter still above the highest
    /// set bit, the hours already used up).
    private func cells(_ readout: SensorLife.Readout, color: Color, strength: Double) -> some View {
        let digits = Array(readout.bits)
        return HStack(spacing: 2) {
            ForEach(digits.indices, id: \.self) { index in
                let cell = RoundedRectangle(cornerRadius: 1)
                if digits[index] == "1" {
                    cell.fill(color.opacity(0.9 * strength))
                        .shadow(color: color.opacity(0.8 * strength), radius: 2.5)
                        .frame(width: 4.5, height: 8)
                } else {
                    cell.strokeBorder(
                        color.opacity(SensorLife.bitOpacity(bits: readout.bits, index: index) * 1.5),
                        lineWidth: 0.6
                    )
                    .frame(width: 4.5, height: 8)
                }
            }
        }
    }
}
