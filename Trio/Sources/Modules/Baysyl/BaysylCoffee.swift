import SwiftUI
import UIKit

// The "Coffee" button: one tap queues an inert Nightscout Note ("Coffee: with cream") in the note outbox.
//
// Reporting only. Nothing here creates a carb, fat or protein entry, a bolus, a temp target or an override,
// and nothing here is read by the algorithm. The only thing that leaves the phone is a Note (text and time)
// through the existing Note upload to the user's own Nightscout.

// MARK: - Rules (pure)

enum BaysylCoffee {
    /// The whole Note. Fixed text: nothing typed, measured or personal is ever added to it.
    static let noteText = "Coffee: with cream"
    /// A second tap inside this many seconds is ignored (double-tap guard). Short on purpose: a deliberate
    /// second coffee half a minute later must count.
    static let repeatGuard: TimeInterval = 20
    /// How long the confirmation line stays under the buttons.
    static let messageDuration: TimeInterval = 4

    enum TapResult: Equatable {
        /// A Note was queued for this time.
        case logged(Date)
        /// Nothing was queued: a coffee was already logged at this time, less than `repeatGuard` ago.
        case alreadyLogged(Date)
    }

    /// What a tap at `now` does, given when the last coffee was logged. A last time in the future (the clock
    /// was set back) does not block.
    static func decide(now: Date, lastLogged: Date?) -> TapResult {
        if let lastLogged {
            let elapsed = now.timeIntervalSince(lastLogged)
            if elapsed >= 0, elapsed < repeatGuard { return .alreadyLogged(lastLogged) }
        }
        return .logged(now)
    }

    /// "2:14 pm".
    static func timeText(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date).lowercased()
    }

    /// "Coffee logged 2:14 pm" / "Coffee already logged 2:14 pm".
    static func message(for result: TapResult, timeZone: TimeZone = .current) -> String {
        switch result {
        case let .logged(date): return "Coffee logged \(timeText(date, timeZone: timeZone))"
        case let .alreadyLogged(date): return "Coffee already logged \(timeText(date, timeZone: timeZone))"
        }
    }

    /// The button is shown: the switch is on (a missing value means on) and safe mode is off.
    static func isButtonOn(defaults: UserDefaults, safeMode: Bool) -> Bool {
        BaysylAddOns.isOn(key: BaysylAddOns.coffeeButtonKey, defaults: defaults, safeMode: safeMode)
    }
}

// MARK: - Ledger (pure)

/// The phone's own count of coffee taps: the tap times of the last 72 hours (at most 60) and a running count for the local day (with the
/// day before, so a whole finished day can be compared with the Notes that reached Nightscout). State, not a
/// setting; kept in UserDefaults under one key and reported in the settings snapshot. Nothing reads it back
/// into Trio.
struct BaysylCoffeeLedger: Equatable {
    static let key = "bryan.coffee.ledger"
    /// Enough for the Home chart's whole history: at most this many taps, none older than `keptAge`.
    static let keptTaps = 60
    static let keptAge: TimeInterval = 72 * 60 * 60

    /// Oldest first, at most `keptTaps`.
    var taps: [Date] = []
    /// The local day `count` belongs to, "2026-11-30". Empty before the first tap.
    var day = ""
    var count = 0
    /// The last day with a tap before `day`, and its count.
    var previousDay = ""
    var previousCount = 0

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    mutating func record(_ date: Date, calendar: Calendar) {
        let key = Self.dayKey(date, calendar: calendar)
        if key != day {
            if !day.isEmpty {
                previousDay = day
                previousCount = count
            }
            day = key
            count = 0
        }
        count += 1
        let cutoff = date.addingTimeInterval(-Self.keptAge)
        // A tap "after" the new one (the clock was set back) is kept: only age drops a tap.
        taps = Array((taps + [date]).filter { $0 >= cutoff }.suffix(Self.keptTaps))
    }

    var lastTap: Date? { taps.last }

    func tapsToday(now: Date, calendar: Calendar) -> Int {
        day == Self.dayKey(now, calendar: calendar) ? count : 0
    }

    func tapsYesterday(now: Date, calendar: Calendar) -> Int {
        guard let before = calendar.date(byAdding: .day, value: -1, to: now) else { return 0 }
        let yesterday = Self.dayKey(before, calendar: calendar)
        if day == yesterday { return count }
        if previousDay == yesterday, day == Self.dayKey(now, calendar: calendar) { return previousCount }
        return 0
    }

    // One property-list dictionary, so a tap is a single UserDefaults write.

    var stored: [String: Any] {
        [
            "taps": taps.map(\.timeIntervalSince1970),
            "day": day,
            "count": count,
            "previousDay": previousDay,
            "previousCount": previousCount
        ]
    }

    init() {}

    init(stored: [String: Any]?) {
        guard let stored else { return }
        taps = ((stored["taps"] as? [Double]) ?? []).filter(\.isFinite).suffix(Self.keptTaps)
            .map { Date(timeIntervalSince1970: $0) }
        day = (stored["day"] as? String) ?? ""
        count = max(0, (stored["count"] as? Int) ?? 0)
        previousDay = (stored["previousDay"] as? String) ?? ""
        previousCount = max(0, (stored["previousCount"] as? Int) ?? 0)
    }

    static func load(from defaults: UserDefaults) -> BaysylCoffeeLedger {
        BaysylCoffeeLedger(stored: defaults.dictionary(forKey: key))
    }

    func save(to defaults: UserDefaults) {
        defaults.set(stored, forKey: Self.key)
    }
}

// MARK: - Coffee on the chart (pure)

/// Where the coffee taps sit on the Home chart. Display only: tap times in, marker positions out.
enum BaysylCoffeeMarks {
    struct Mark: Equatable {
        /// The first tap of the group.
        let date: Date
        /// How many taps the marker stands for.
        let count: Int
        /// 0 at the window's start, 1 at its end.
        let fraction: Double
    }

    /// Taps closer together than this are always one marker, however far the chart is zoomed in.
    static let leastCollapse: TimeInterval = 5 * 60
    /// The marker's width on the chart, in points: two markers never sit closer than this.
    static let markerWidth: Double = 14

    /// The time two markers must be apart to be drawn separately, for a chart `chartWidth` points wide that
    /// shows `visibleSeconds`.
    static func collapseWithin(visibleSeconds: TimeInterval, chartWidth: Double) -> TimeInterval {
        guard chartWidth > 0, visibleSeconds > 0 else { return leastCollapse }
        return max(leastCollapse, visibleSeconds * markerWidth / chartWidth)
    }

    /// The markers inside `windowStart ... windowEnd`, in time order. A tap less than `collapseWithin` after
    /// the first tap of the marker before it joins that marker (and raises its count). Empty for an empty
    /// window.
    static func marks(
        taps: [Date],
        windowStart: Date,
        windowEnd: Date,
        collapseWithin: TimeInterval = leastCollapse
    ) -> [Mark] {
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        var groups: [(date: Date, count: Int)] = []
        for tap in taps.filter({ $0 >= windowStart && $0 <= windowEnd }).sorted() {
            if let last = groups.last, tap.timeIntervalSince(last.date) < collapseWithin {
                groups[groups.count - 1].count += 1
            } else {
                groups.append((tap, 1))
            }
        }
        return groups.map {
            Mark(date: $0.date, count: $0.count, fraction: $0.date.timeIntervalSince(windowStart) / span)
        }
    }

    /// The marker under the scrubbed time: the nearest one within `tolerance`, or nil.
    static func mark(at selected: Date?, in marks: [Mark], tolerance: TimeInterval) -> Mark? {
        guard let selected else { return nil }
        return marks
            .map { (mark: $0, distance: abs($0.date.timeIntervalSince(selected))) }
            .filter { $0.distance <= tolerance }
            .min { $0.distance < $1.distance }?.mark
    }

    /// "COFFEE 7:07 am", or "COFFEE x2 7:07 am" for a marker that stands for two taps.
    static func chipText(_ mark: Mark, timeZone: TimeZone = .current) -> String {
        "COFFEE " + (mark.count > 1 ? "x\(mark.count) " : "") + BaysylCoffee.timeText(mark.date, timeZone: timeZone)
    }
}

// MARK: - Log

/// Remembers when the last coffee was logged (so the double-tap guard outlives the screen) and queues the Note.
final class BaysylCoffeeLog {
    /// State, not a setting: the time of the last logged coffee.
    static let lastLoggedKey = "bryan.coffee.lastLoggedAt"
    /// State, not a setting: goes up by one with every logged coffee, so a view can watch for a new one.
    static let serialKey = "bryan.coffee.serial"

    static let shared = BaysylCoffeeLog(defaults: .standard, outbox: .shared)

    private let defaults: UserDefaults
    private let outbox: BaysylNoteOutbox
    private let calendar: Calendar
    private let lock = NSLock()

    init(defaults: UserDefaults, outbox: BaysylNoteOutbox, calendar: Calendar = .current) {
        self.defaults = defaults
        self.outbox = outbox
        self.calendar = calendar
    }

    /// The phone's own count of taps (see `BaysylCoffeeLedger`).
    var ledger: BaysylCoffeeLedger {
        BaysylCoffeeLedger.load(from: defaults)
    }

    var lastLogged: Date? {
        defaults.object(forKey: Self.lastLoggedKey) as? Date
    }

    /// One tap. Queues the Note unless one was queued less than `BaysylCoffee.repeatGuard` ago.
    /// Does not upload: the caller asks the outbox to flush.
    @discardableResult func tap(now: Date = Date()) -> BaysylCoffee.TapResult {
        lock.lock()
        defer { lock.unlock() }
        let result = BaysylCoffee.decide(now: now, lastLogged: lastLogged)
        if case let .logged(date) = result {
            outbox.enqueue(BaysylCoffee.noteText, at: date)
            defaults.set(date, forKey: Self.lastLoggedKey)
            // Counted only when a Note was queued, so the count and the Notes can be compared one to one.
            var ledger = BaysylCoffeeLedger.load(from: defaults)
            ledger.record(date, calendar: calendar)
            ledger.save(to: defaults)
            // What the Home chart watches to draw the new marker.
            defaults.set(defaults.integer(forKey: Self.serialKey) + 1, forKey: Self.serialKey)
        }
        return result
    }
}

// MARK: - The one tap action (shared by every Coffee button)

extension BaysylCoffeeLog {
    /// What every Coffee button does when tapped: the guarded tap on the shared log, the haptic, and (when a
    /// Note was queued) a flush of the outbox. Returns the confirmation line to show.
    @MainActor static func buttonTapped() -> String {
        let result = shared.tap()
        switch result {
        case .logged:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            BaysylStartup.flushOutbox()
        case .alreadyLogged:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        return BaysylCoffee.message(for: result)
    }
}

// MARK: - Button

/// The cup button, drawn to sit in the row of one-tap meal preset buttons. It reports what happened through
/// `message`; the row shows that line and clears it.
struct BaysylCoffeeButton: View {
    @Binding var message: String?

    static let title = "Coffee"
    static let symbol = "cup.and.saucer.fill"

    private enum Config {
        static let iconSize: CGFloat = 44
        static let buttonWidth: CGFloat = 64
    }

    var body: some View {
        Button {
            message = BaysylCoffeeLog.buttonTapped()
        } label: {
            VStack(spacing: 4) {
                icon
                Text(verbatim: Self.title)
                    .font(.caption2)
                    .offworldChipText()
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }
            .frame(width: Config.buttonWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Log coffee with cream"))
        .accessibilityValue(Text(verbatim: message ?? ""))
    }

    @ViewBuilder private var icon: some View {
        let themed = OffworldTheme.isEnabled
        let lit = message != nil
        ZStack {
            if themed {
                BaysylCyberCoffeeIcon(size: Config.iconSize, lit: lit, filled: true)
            } else {
                Circle().fill(Color.brown.opacity(lit ? 0.3 : 0.15))
                if lit {
                    Circle().strokeBorder(Color.brown, lineWidth: 1.5)
                }
                Image(systemName: Self.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.brown)
            }
        }
        .frame(width: Config.iconSize, height: Config.iconSize)
    }
}

// MARK: - Off-world icon ("cyber coffee")

/// The cup, as line art in a unit square: an angular mug with cut lower corners and a bracket handle, the
/// level of the coffee, and steam drawn as two circuit traces (right-angle jogs, each ending in a node).
/// Paths only; nothing here moves.
struct BaysylCyberCupShape: Shape {
    enum Part: CaseIterable {
        /// Mug outline, handle and coffee level.
        case cup
        /// The two traces rising from the mug.
        case steam
        /// The round ends of the traces.
        case nodes
    }

    let part: Part

    /// The mug outline in unit coordinates (y down), clockwise from the top-left of the rim.
    static let mug: [CGPoint] = [
        CGPoint(x: 0.16, y: 0.46), CGPoint(x: 0.68, y: 0.46), CGPoint(x: 0.68, y: 0.76),
        CGPoint(x: 0.58, y: 0.88), CGPoint(x: 0.26, y: 0.88), CGPoint(x: 0.16, y: 0.76)
    ]
    static let handle: [CGPoint] = [
        CGPoint(x: 0.68, y: 0.54), CGPoint(x: 0.86, y: 0.54), CGPoint(x: 0.86, y: 0.68), CGPoint(x: 0.68, y: 0.76)
    ]
    static let level: [CGPoint] = [CGPoint(x: 0.25, y: 0.58), CGPoint(x: 0.59, y: 0.58)]
    /// Each trace runs from just above the rim to its node.
    static let traces: [[CGPoint]] = [
        [CGPoint(x: 0.30, y: 0.38), CGPoint(x: 0.30, y: 0.28), CGPoint(x: 0.40, y: 0.20), CGPoint(x: 0.40, y: 0.13)],
        [CGPoint(x: 0.54, y: 0.38), CGPoint(x: 0.54, y: 0.33), CGPoint(x: 0.63, y: 0.26), CGPoint(x: 0.63, y: 0.22)]
    ]
    static let nodeRadius: CGFloat = 0.035

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func point(_ unit: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + unit.x * side, y: origin.y + unit.y * side)
        }
        var path = Path()
        switch part {
        case .cup:
            path.addLines(Self.mug.map(point))
            path.closeSubpath()
            path.addLines(Self.handle.map(point))
            path.addLines(Self.level.map(point))
        case .steam:
            for trace in Self.traces {
                path.addLines(trace.map(point))
            }
        case .nodes:
            let radius = Self.nodeRadius * side
            for trace in Self.traces {
                guard let end = trace.last else { continue }
                let centre = point(CGPoint(x: end.x, y: end.y - Self.nodeRadius))
                path.addEllipse(in: CGRect(
                    x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2
                ))
            }
        }
        return path
    }
}

/// The Coffee control while the Off-world theme is on: the line-art cup in gold with a static copper "glitch
/// ghost" a point to the side, inside a cut-corner HUD frame (brass; gold while the confirmation shows).
/// Static: no timeline, no animation.
struct BaysylCyberCoffeeIcon: View {
    let size: CGFloat
    /// The confirmation line is showing.
    let lit: Bool
    /// The frame has the raised panel fill (the Treatments row); the Home chip is drawn open.
    let filled: Bool
    /// A round rim like the alarm bell it sits beside on Home, instead of the cut-corner frame.
    var round = false

    var body: some View {
        let gold = OffworldTheme.Swatch.gold.color
        let frame = OffworldLiveCutShape(cut: size * 0.2)
        let line = max(1, size / 26)
        let stroke = StrokeStyle(lineWidth: line, lineCap: .square, lineJoin: .miter)
        ZStack {
            if round {
                // Same rim as the bell; gold while the confirmation shows.
                Circle().stroke(lit ? gold : OffworldTheme.roundButtonRim, lineWidth: 1.5)
            } else {
                if filled {
                    frame.fill(OffworldTheme.Swatch.panelRaised.color)
                }
                frame.strokeBorder(
                    lit ? AnyShapeStyle(gold) : AnyShapeStyle(OffworldTheme.brassRim),
                    lineWidth: lit ? 1.5 : 1
                )
            }
            cup(gold: gold, stroke: stroke, line: line)
                .padding(round ? size * 0.14 : size * 0.06)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func cup(gold: Color, stroke: StrokeStyle, line: CGFloat) -> some View {
        ZStack {
            // The ghost: the same cup, a point to the right, in copper.
            BaysylCyberCupShape(part: .cup)
                .stroke(OffworldTheme.Swatch.copper.color.opacity(0.55), style: stroke)
                .offset(x: max(1, size / 22), y: 0)
            BaysylCyberCupShape(part: .cup).stroke(gold, style: stroke)
                .offworldGlow(gold)
            BaysylCyberCupShape(part: .steam)
                .stroke(OffworldTheme.Swatch.chrome.color.opacity(0.9), style: StrokeStyle(lineWidth: line * 0.8))
            BaysylCyberCupShape(part: .nodes).fill(gold)
        }
    }
}

// MARK: - Home screen chip

/// The one-tap Coffee control on Home: a 32 pt round chip, the same size and rim as the alarm bell it sits
/// beside in the IOB / COB row. Same action as `BaysylCoffeeButton` (`BaysylCoffeeLog.buttonTapped`).
struct BaysylCoffeeHomeChip: View {
    @Binding var message: String?

    static let accessibilityLabel = "Log coffee"
    static let size: CGFloat = 32

    var body: some View {
        let themed = OffworldTheme.isEnabled
        let lit = message != nil
        Button {
            let line = BaysylCoffeeLog.buttonTapped()
            message = line
            UIAccessibility.post(notification: .announcement, argument: line)
        } label: {
            Group {
                if themed {
                    BaysylCyberCoffeeIcon(size: Self.size, lit: lit, filled: false, round: true)
                } else {
                    Image(systemName: BaysylCoffeeButton.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: Self.size, height: Self.size)
                        .overlay(Circle().stroke(Color.primary.opacity(lit ? 0.9 : 0.4), lineWidth: 2))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel))
        .accessibilityValue(Text(verbatim: message ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// The confirmation line on Home, drawn as an overlay so nothing moves. Not a control: taps pass through.
struct BaysylCoffeeToast: View {
    let message: String?

    var body: some View {
        ZStack {
            if let message {
                let themed = OffworldTheme.isEnabled
                Text(verbatim: message)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(themed ? AnyShapeStyle(OffworldTheme.Swatch.gold.color) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background {
                        if themed {
                            Capsule().fill(OffworldTheme.Swatch.panelRaised.color)
                        } else {
                            Capsule().fill(.regularMaterial)
                        }
                    }
                    .overlay(
                        Capsule().stroke(
                            themed ? OffworldTheme.Swatch.brass.color : Color.primary.opacity(0.25),
                            lineWidth: 1
                        )
                    )
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: message)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Clears a Coffee confirmation line after `BaysylCoffee.messageDuration`; a new tap restarts the wait.
    func baysylCoffeeMessageExpiry(_ message: Binding<String?>) -> some View {
        task(id: message.wrappedValue) {
            guard message.wrappedValue != nil else { return }
            try? await Task.sleep(nanoseconds: UInt64(BaysylCoffee.messageDuration * 1_000_000_000))
            if !Task.isCancelled { message.wrappedValue = nil }
        }
    }
}

// MARK: - Chart marker

/// One coffee on the Home chart: the cup, tiny. Off-world: the line-art cup in gold with a faint glow.
/// Stock: the SF Symbol cup. A marker that stands for more than one tap carries the count. Not a control.
struct BaysylCoffeeChartMarker: View {
    let count: Int

    static let size: CGFloat = 14

    var body: some View {
        HStack(spacing: 1) {
            if OffworldTheme.isEnabled {
                let gold = OffworldTheme.Swatch.gold.color
                ZStack {
                    BaysylCyberCupShape(part: .cup)
                        .stroke(gold, style: StrokeStyle(lineWidth: 1, lineCap: .square, lineJoin: .miter))
                    BaysylCyberCupShape(part: .steam)
                        .stroke(OffworldTheme.Swatch.chrome.color.opacity(0.9), lineWidth: 0.7)
                }
                .frame(width: Self.size, height: Self.size)
                .shadow(color: gold.opacity(0.6), radius: 2.5)
                if count > 1 {
                    Text(verbatim: "\(count)")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundStyle(gold)
                }
            } else {
                Image(systemName: BaysylCoffeeButton.symbol)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color.brown)
                if count > 1 {
                    Text(verbatim: "\(count)")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
