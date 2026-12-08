import Foundation

// Settings history, restore and suggestions for the three schedule editors (basal, ISF, carb ratio).
//
// This file is pure: no I/O, no clock (callers pass `now`), no UI, no locks.
//
// What it can produce for an editor is a list of `TherapySettingItem`s, which the editor's view puts into its
// own in-memory `therapyItems` field exactly as if the values had been picked on the wheel. Nothing in this
// file, nor in `SettingsHistory.swift` or `SettingsSuggestionViews.swift`, stores a therapy setting: the stock
// Save button in each editor stays the only way a schedule reaches storage, the pump or the loop.
// (`SettingsSuggestionsTests` checks these three files for every call that could store one.)

// MARK: - Kinds and steps

/// The three schedules this feature can fill. One kind per action, always.
enum TherapyKind: String, Codable, CaseIterable, Sendable {
    case basal
    case isf
    case cr

    /// As shown on screen.
    var title: String {
        switch self {
        case .basal: return "Basal"
        case .isf: return "ISF"
        case .cr: return "Carb ratio"
        }
    }

    /// As written inside a sentence and in the Nightscout Note.
    var noteName: String {
        switch self {
        case .basal: return "basal"
        case .isf: return "ISF"
        case .cr: return "carb ratio"
        }
    }
}

/// One step of a schedule: minutes after local midnight (wall clock, no time zone) and the value in the unit the
/// schedule is stored in (U/h, mg/dL per U, g per U).
struct TherapyStep: Codable, Equatable, Hashable, Sendable {
    var minutes: Int
    var value: Decimal
}

enum TherapySchedule {
    /// The editors' own time grid (`timeValues`: every 30 minutes from 00:00 to 23:30).
    static let gridMinutes = 30
    static let dayMinutes = 24 * 60
    /// The most entries the stock editor accepts (`TherapySettingEditorView.cannotAddMoreEntries`).
    static let maxSteps = 48

    /// The value in force at `minute` (the last step starting at or before it). `steps` must be in time order.
    static func value(at minute: Int, in steps: [TherapyStep]) -> Decimal? {
        var found: Decimal?
        for step in steps {
            guard step.minutes <= minute else { break }
            found = step.value
        }
        return found
    }

    /// Units per day of a basal schedule in time order (each rate times the hours it runs, to midnight).
    /// Safe for any input: times are clamped into the day before any arithmetic, so a corrupt step time
    /// (even Int.min or Int.max) cannot overflow; a step that runs for no time or has no number adds nothing.
    static func dailyTotal(_ steps: [TherapyStep]) -> Decimal {
        var total: Decimal = 0
        for (index, step) in steps.enumerated() {
            let start: Int = min(max(step.minutes, 0), dayMinutes)
            let rawEnd: Int = index + 1 < steps.count ? steps[index + 1].minutes : dayMinutes
            let end: Int = min(max(rawEnd, 0), dayMinutes)
            guard end > start, !step.value.isNaN else { continue }
            let minutes = Decimal(end - start)
            total += step.value * minutes / 60
        }
        return total
    }

    /// A schedule that could have come out of a stock editor: 1 to 48 steps, the first at 00:00, every time on
    /// the 30-minute grid inside the day and later than the one before, every value a positive usable number.
    /// Comparisons only, so it is safe for any input. History keeps and shows only schedules that pass.
    static func isWellFormed(_ steps: [TherapyStep]) -> Bool {
        guard !steps.isEmpty, steps.count <= maxSteps, steps[0].minutes == 0 else { return false }
        var previous: Int = -1
        for step in steps {
            guard step.minutes >= 0, step.minutes < dayMinutes else { return false }
            guard step.minutes % gridMinutes == 0, step.minutes > previous else { return false }
            guard !step.value.isNaN, step.value > 0, step.value < TherapyCheck.absurd else { return false }
            previous = step.minutes
        }
        return true
    }

    /// The same times and the same values (within `TherapyBounds.tolerance`, which only absorbs binary noise).
    static func same(_ first: [TherapyStep], _ second: [TherapyStep]) -> Bool {
        guard first.count == second.count else { return false }
        for (one, other) in zip(first, second) {
            guard one.minutes == other.minutes else { return false }
            guard !one.value.isNaN, !other.value.isNaN else { return false }
            guard abs(one.value - other.value) < TherapyBounds.tolerance else { return false }
        }
        return true
    }

    /// Strict "HH:MM" (two digits, a colon, two digits; 00:00 to 23:59) to minutes after midnight. No Date, no
    /// time zone: a schedule step is a wall-clock time of day.
    static func parseClock(_ text: String) -> Int? {
        let characters = Array(text)
        guard characters.count == 5, characters[2] == ":" else { return nil }
        let digits = [characters[0], characters[1], characters[3], characters[4]]
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard let hours = Int(String(characters[0 ... 1])), let minutes = Int(String(characters[3 ... 4])) else { return nil }
        guard (0 ... 23).contains(hours), (0 ... 59).contains(minutes) else { return nil }
        return hours * 60 + minutes
    }

    /// Minutes after midnight as "HH:MM" (24-hour, for reasons and logs).
    static func clock(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}

// MARK: - Formatting (fixed, for reasons, logs and the review screen)

enum TherapyFormat {
    static func unit(_ kind: TherapyKind, units: GlucoseUnits) -> String {
        switch kind {
        case .basal: return "U/h"
        case .isf: return units == .mmolL ? "mmol/L/U" : "mg/dL/U"
        case .cr: return "g/U"
        }
    }

    /// A value as the editor shows it: basal with 2-3 decimals, ISF whole mg/dL or mmol/L with one decimal,
    /// carb ratio with up to one decimal.
    static func value(_ value: Decimal, kind: TherapyKind, units: GlucoseUnits) -> String {
        switch kind {
        case .basal:
            return number(value, minimumFractionDigits: 2, maximumFractionDigits: 3)
        case .isf:
            if units == .mmolL { return number(value.asMmolL, minimumFractionDigits: 1, maximumFractionDigits: 1) }
            return number(value, minimumFractionDigits: 0, maximumFractionDigits: 0)
        case .cr:
            return number(value, minimumFractionDigits: 0, maximumFractionDigits: 1)
        }
    }

    static func withUnit(_ value: Decimal, kind: TherapyKind, units: GlucoseUnits) -> String {
        self.value(value, kind: kind, units: units) + " " + unit(kind, units: units)
    }

    static func number(_ value: Decimal, minimumFractionDigits: Int, maximumFractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = minimumFractionDigits
        formatter.maximumFractionDigits = maximumFractionDigits
        return formatter.string(from: value as NSDecimalNumber) ?? "\(value)"
    }

    /// "+10%", "-8%", "0%".
    static func percent(_ percent: Int) -> String {
        percent > 0 ? "+\(percent)%" : "\(percent)%"
    }
}

// MARK: - What the editor offers

/// Everything the checks need to know about the open editor. Built by the editor's view from its own state.
struct TherapyEditorFrame {
    var kind: TherapyKind
    /// The editor's `timeValues` (seconds after midnight).
    var timeOptions: [TimeInterval]
    /// The editor's `rateValues`: the only values its wheel can show. For ISF these are mg/dL whatever the
    /// display unit; with mmol/L on screen the list skips mg/dL values that would show the same mmol/L text.
    var valueOptions: [Decimal]
    /// The glucose unit on screen (only matters for ISF).
    var units: GlucoseUnits = .mgdL
    /// The pump's maximum basal as the stored pump settings hold it, read without any default standing in.
    /// Basal only; nil = it could not be read, which rejects.
    var maxBasal: Decimal?
    var maxSteps: Int = TherapySchedule.maxSteps
}

enum TherapyBounds {
    /// Absolute bounds from the spec (basal 0.05 to the pump's max basal; ISF 15-400 mg/dL/U; CR 2-150 g/U).
    /// The editor's own value list narrows them further (an option that is not on the wheel is never loadable).
    static func range(_ kind: TherapyKind, maxBasal: Decimal?) -> ClosedRange<Decimal>? {
        switch kind {
        case .basal:
            guard let maxBasal, maxBasal >= 0.05 else { return nil }
            return Decimal(string: "0.05")! ... maxBasal
        case .isf: return 15 ... 400
        case .cr: return 2 ... 150
        }
    }

    /// How close a value must be to one of the editor's options to count as that option: only enough to absorb
    /// binary noise (the basal options come from the pump driver as Doubles, so 0.05 may be 0.0500000000000000027
    /// as a Decimal). A value between two options is not rounded to either: it is rejected.
    static let tolerance = Decimal(string: "0.0001")!
}

// MARK: - The checks

struct TherapyCheckFailure: Error, Equatable {
    let reason: String
}

/// What the review screen shows and what "Load into editor" puts into the editor.
struct TherapyReview: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        var minutes: Int
        var old: Decimal?
        var new: Decimal
        /// Whole percent from old to new; nil when there was no old value.
        var percent: Int?
    }

    var kind: TherapyKind
    /// The checked schedule, every value replaced by the exact editor option it stands for.
    var steps: [TherapyStep]
    /// One row per time where either schedule has a step, in time order.
    var rows: [Row]
    /// Basal only: units per day before and after.
    var oldTotal: Decimal?
    var newTotal: Decimal?
}

enum TherapyCheck {
    /// A suggestion may move each value by at most this fraction of the value it replaces at that time of day.
    static let maxChange = Decimal(string: "0.3")!
    /// No schedule value can sensibly be this large; JSON numbers beyond it are treated as unusable.
    static let absurd: Decimal = 10000

    /// Every rule of the spec, in a fixed order; the first broken rule is the reason given.
    /// `limitChange` is true for a suggestion (the 30% rule applies) and false for a restore (it was his own
    /// value), which is still held to the grid, the editor's options and the absolute bounds.
    static func evaluate(
        _ steps: [TherapyStep],
        kind: TherapyKind,
        baseline: [TherapyStep],
        frame: TherapyEditorFrame,
        limitChange: Bool
    ) -> Result<TherapyReview, TherapyCheckFailure> {
        func fail(_ text: String) -> Result<TherapyReview, TherapyCheckFailure> {
            .failure(TherapyCheckFailure(reason: text))
        }

        guard kind == frame.kind else {
            return fail("It is a \(kind.noteName) schedule; this is the \(frame.kind.noteName) editor.")
        }
        guard !steps.isEmpty else { return fail("It has no steps.") }
        guard steps.count <= frame.maxSteps else {
            return fail("It has \(steps.count) steps; the editor allows \(frame.maxSteps).")
        }
        if let problem = gridProblem(steps, frame: frame) { return fail(problem) }

        guard let bounds = TherapyBounds.range(kind, maxBasal: frame.maxBasal) else {
            return fail("The pump's maximum basal is not known, so no basal rate can be checked.")
        }
        var snapped: [TherapyStep] = []
        for step in steps {
            let shown = TherapySchedule.clock(step.minutes)
            guard !step.value.isNaN, step.value > 0, step.value < absurd else {
                return fail("At \(shown) the value is not a usable number.")
            }
            guard let option = snap(step.value, frame: frame, allowDisplayEquivalent: !limitChange) else {
                let text = TherapyFormat.withUnit(step.value, kind: kind, units: frame.units)
                return fail("At \(shown), \(text) is not a value the editor offers.")
            }
            guard bounds.contains(option) else {
                let text = TherapyFormat.withUnit(option, kind: kind, units: frame.units)
                let low = TherapyFormat.value(bounds.lowerBound, kind: kind, units: frame.units)
                let high = TherapyFormat.value(bounds.upperBound, kind: kind, units: frame.units)
                return fail("At \(shown), \(text) is outside the allowed \(low) to \(high).")
            }
            snapped.append(TherapyStep(minutes: step.minutes, value: option))
        }

        let baselineUsable = !baseline.isEmpty && baseline.first?.minutes == 0
            && zip(baseline, baseline.dropFirst()).allSatisfy { $0.minutes < $1.minutes }
            && baseline.allSatisfy { !$0.value.isNaN && $0.value > 0 }
        if limitChange {
            guard baselineUsable else { return fail("There is no saved schedule to compare it with.") }
            if let problem = changeProblem(snapped, baseline: baseline, kind: kind, units: frame.units) {
                return fail(problem)
            }
        }
        if baselineUsable, TherapySchedule.same(snapped, baseline) {
            return fail("It is the same as the saved schedule: there is nothing to change.")
        }

        return .success(review(snapped, baseline: baselineUsable ? baseline : [], kind: kind))
    }

    /// Times on the grid, first at 00:00, strictly increasing (no duplicates, no reordering).
    static func gridProblem(_ steps: [TherapyStep], frame: TherapyEditorFrame) -> String? {
        let allowed = Set(frame.timeOptions.map { Int(($0 / 60).rounded()) })
        for (index, step) in steps.enumerated() {
            let shown = step.minutes >= 0 && step.minutes < TherapySchedule.dayMinutes
                ? TherapySchedule.clock(step.minutes) : "step \(index + 1)"
            guard step.minutes >= 0, step.minutes < TherapySchedule.dayMinutes,
                  step.minutes % TherapySchedule.gridMinutes == 0, allowed.contains(step.minutes)
            else { return "\(shown) is not on the editor's 30-minute grid." }
            if index > 0 {
                let previous = steps[index - 1].minutes
                if step.minutes == previous { return "Two steps start at \(shown)." }
                if step.minutes < previous { return "The steps are not in time order (\(shown) comes after a later time)." }
            }
        }
        guard steps.first?.minutes == 0 else { return "The first step must start at 00:00." }
        return nil
    }

    /// The 30% rule, checked on every half hour of the day, so a step that is added, moved or removed is held
    /// to it as well as a changed value.
    static func changeProblem(
        _ steps: [TherapyStep],
        baseline: [TherapyStep],
        kind: TherapyKind,
        units: GlucoseUnits
    ) -> String? {
        for minute in stride(from: 0, to: TherapySchedule.dayMinutes, by: TherapySchedule.gridMinutes) {
            guard let old = TherapySchedule.value(at: minute, in: baseline),
                  let new = TherapySchedule.value(at: minute, in: steps), old > 0 else { continue }
            let change = abs(new - old) / old
            guard change > maxChange else { continue }
            let from = TherapyFormat.value(old, kind: kind, units: units)
            let to = TherapyFormat.withUnit(new, kind: kind, units: units)
            let percentText = TherapyFormat.percent(percent(old: old, new: new))
            return "At \(TherapySchedule.clock(minute)), \(from) to \(to) is \(percentText): a suggestion may change "
                + "each value by at most 30%."
        }
        return nil
    }

    /// The editor option a value stands for, or nil. A suggestion's value must be an option exactly (a value
    /// between two options is rejected, never rounded). Only for a restore (`allowDisplayEquivalent`), and only
    /// with mmol/L on screen, an ISF value also counts as the option that shows the same mmol/L text (what
    /// picking it on the wheel would store); the review shows that option.
    static func snap(_ value: Decimal, frame: TherapyEditorFrame, allowDisplayEquivalent: Bool) -> Decimal? {
        let tolerance = TherapyBounds.tolerance
        if let exact = frame.valueOptions.first(where: { abs($0 - value) < tolerance }) { return exact }
        if allowDisplayEquivalent, frame.kind == .isf, frame.units == .mmolL {
            let shown = value.asMmolL
            return frame.valueOptions.first { $0.asMmolL == shown }
        }
        return nil
    }

    static func percent(old: Decimal, new: Decimal) -> Int {
        guard old > 0 else { return 0 }
        let ratio = NSDecimalNumber(decimal: (new - old) / old * 100).doubleValue
        guard ratio.isFinite else { return 0 }
        // Clamped before the conversion: Int(_:) traps on a Double outside Int's range.
        let clamped: Double = min(max(ratio.rounded(), -1_000_000), 1_000_000)
        return Int(clamped)
    }

    static func review(_ steps: [TherapyStep], baseline: [TherapyStep], kind: TherapyKind) -> TherapyReview {
        let times = Set(steps.map(\.minutes)).union(baseline.map(\.minutes)).sorted()
        var rows: [TherapyReview.Row] = []
        for minute in times {
            guard let new = TherapySchedule.value(at: minute, in: steps) else { continue }
            let old = TherapySchedule.value(at: minute, in: baseline)
            rows.append(TherapyReview.Row(
                minutes: minute,
                old: old,
                new: new,
                percent: old.map { percent(old: $0, new: new) }
            ))
        }
        let totals = kind == .basal
        return TherapyReview(
            kind: kind,
            steps: steps,
            rows: rows,
            oldTotal: totals && !baseline.isEmpty ? TherapySchedule.dailyTotal(baseline) : nil,
            newTotal: totals ? TherapySchedule.dailyTotal(steps) : nil
        )
    }
}

// MARK: - Mapping to and from the editor's fields

enum TherapyEditorMapping {
    /// What "Load into editor" puts into the editor's `therapyItems`: the same items the wheel produces (time
    /// in seconds after midnight, the value an exact element of the editor's options). Nothing else.
    static func items(_ steps: [TherapyStep]) -> [TherapySettingItem] {
        steps.map { TherapySettingItem(time: TimeInterval($0.minutes * 60), value: $0.value) }
    }

    /// True when the stock editor will take every step exactly: it looks a loaded time up within one second
    /// and a loaded value by equality, and silently falls back to its FIRST option (0.05 U/h, ISF 9, CR 1.0)
    /// when a lookup fails. Checked right before a load so that fallback can never be reached from here.
    static func fits(_ steps: [TherapyStep], frame: TherapyEditorFrame) -> Bool {
        for step in steps {
            guard step.minutes >= 0, step.minutes < TherapySchedule.dayMinutes else { return false }
            let time = TimeInterval(step.minutes * 60)
            guard frame.timeOptions.contains(where: { abs($0 - time) < 1 }) else { return false }
            guard frame.valueOptions.firstIndex(of: step.value) != nil else { return false }
        }
        return true
    }

    /// Steps from the editor's items (time and value as the wheel holds them).
    static func steps(_ items: [TherapySettingItem]) -> [TherapyStep] {
        items.map { TherapyStep(minutes: Int(($0.time / 60).rounded()), value: $0.value) }
    }

    /// Steps from the stock editors' index-based items. An index outside its list is skipped, never trapped on.
    static func steps(indices: [(time: Int, value: Int)], timeOptions: [TimeInterval], valueOptions: [Decimal]) -> [TherapyStep] {
        indices.compactMap { pair in
            guard timeOptions.indices.contains(pair.time), valueOptions.indices.contains(pair.value) else { return nil }
            return TherapyStep(minutes: Int((timeOptions[pair.time] / 60).rounded()), value: valueOptions[pair.value])
        }
    }
}

// MARK: - Suggestions from the brief

/// One suggestion as the brief carried it, after defensive decoding. `problem` is set when the entry itself is
/// malformed; such a suggestion is shown as rejected with that text and can never be loaded.
struct BaysylSettingsSuggestion: Codable, Equatable, Sendable {
    var id: String
    /// The `type` as given ("basal", "isf", "cr"), capped.
    var type: String
    var createdAt: Date?
    var reason: String
    var steps: [TherapyStep]
    /// The full saved schedule the Mac computed this suggestion from (JSON key "basis", same shape as
    /// "steps"). Required: a suggestion without it, or whose basis is not the schedule saved on the phone
    /// now, is rejected. nil when the brief did not carry one.
    var basis: [TherapyStep]? = nil
    var problem: String?

    var kind: TherapyKind? { TherapyKind(rawValue: type) }
}

enum BaysylSettingsSuggestionDecoder {
    /// More than this many entries in the brief are not read at all.
    static let maxSuggestions = 6
    static let reasonLimit = 200
    static let idLimit = 40
    static let typeLimit = 12

    /// The optional `suggestions` array of the brief. nil when absent or not an array.
    static func decode(_ value: Any?) -> [BaysylSettingsSuggestion]? {
        guard let list = value as? [Any] else { return nil }
        var result: [BaysylSettingsSuggestion] = []
        for raw in list.prefix(maxSuggestions) {
            result.append(entry(raw))
        }
        return result
    }

    /// One entry. Never throws or traps; anything wrong becomes `problem`.
    static func entry(_ value: Any) -> BaysylSettingsSuggestion {
        let raw = value as? [String: Any] ?? [:]
        let id = (raw["id"] as? String).map { String($0.prefix(idLimit + 1)) } ?? ""
        let type = (raw["type"] as? String).map { String($0.prefix(typeLimit)) } ?? ""
        let createdAt = (raw["createdAt"] as? String).flatMap(BaysylBriefDecoder.date(fromISO:))
        let reason = BaysylBriefDecoder.string(raw["reason"], limit: reasonLimit) ?? ""
        var suggestion = BaysylSettingsSuggestion(id: id, type: type, createdAt: createdAt, reason: reason, steps: [])

        if !(value is [String: Any]) {
            suggestion.problem = "The entry is not an object."
            return suggestion
        }
        guard isPlainID(id) else {
            suggestion.problem = "Its id is missing or not plain (letters, digits, dot, dash, underscore; at most 40)."
            return suggestion
        }
        guard TherapyKind(rawValue: type) != nil else {
            suggestion.problem = "Its type must be basal, isf or cr."
            return suggestion
        }
        guard let list = raw["steps"] as? [Any] else {
            suggestion.problem = "It has no steps list."
            return suggestion
        }
        let parsed = stepList(list, label: "Step")
        if let problem = parsed.problem {
            suggestion.problem = problem
            return suggestion
        }
        suggestion.steps = parsed.steps
        if let rawBasis = raw["basis"] {
            guard let basisList = rawBasis as? [Any] else {
                suggestion.problem = "Its basis (the saved schedule it was computed from) is not a list."
                return suggestion
            }
            let basis = stepList(basisList, label: "Basis step")
            if let problem = basis.problem {
                suggestion.problem = problem
                return suggestion
            }
            suggestion.basis = basis.steps
        }
        return suggestion
    }

    /// A list of {start "HH:MM", value}. Anything wrong stops at the first problem.
    static func stepList(_ list: [Any], label: String) -> (steps: [TherapyStep], problem: String?) {
        guard list.count <= TherapySchedule.maxSteps else {
            return ([], "It has \(list.count) steps; the editor allows \(TherapySchedule.maxSteps).")
        }
        var steps: [TherapyStep] = []
        for (index, item) in list.enumerated() {
            guard let step = item as? [String: Any],
                  let start = step["start"] as? String, let minutes = TherapySchedule.parseClock(start)
            else {
                return ([], "\(label) \(index + 1) has no start time written as HH:MM.")
            }
            guard let number = decimal(step["value"]) else {
                return ([], "\(label) \(index + 1) has no usable number as its value.")
            }
            steps.append(TherapyStep(minutes: minutes, value: number))
        }
        return (steps, nil)
    }

    static func isPlainID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= idLimit else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "._-".unicodeScalars.contains(scalar))
        }
    }

    /// A JSON number (not true/false, not text), finite, positive and below `TherapyCheck.absurd`, rounded to
    /// four decimals so 0.55 is 0.55 and not 0.55000000000000004.
    static func decimal(_ value: Any?) -> Decimal? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double > 0, double < 10000 else { return nil }
        return Trio.rounded(Decimal(double), scale: 4, roundingMode: .plain)
    }
}

/// One suggestion a Save used: kept on the phone so it can never be loaded again, and so the next suggestion
/// has to wait. (Stored by `BaysylAppliedLog` in `SettingsHistory.swift`.)
struct BaysylAppliedSuggestion: Codable, Equatable, Sendable {
    var id: String
    var kind: TherapyKind
    var at: Date
}

/// Everything a suggestion is judged against. All of it is read on the phone at the moment of the check.
struct BaysylSuggestionContext {
    /// Every entry of the brief's `suggestions` list (as decoded; at most six are read).
    var all: [BaysylSettingsSuggestion]
    /// The suggestions already saved from; nil = that record could not be read, which rejects.
    var applied: [BaysylAppliedSuggestion]?
    /// The saved schedule exactly as storage holds it; nil = it could not be read, which rejects.
    var stored: [TherapyStep]?
    /// The saved schedule as the open editor shows it (its `initialItems` through its own option lists).
    var shownSaved: [TherapyStep]
    var frame: TherapyEditorFrame
    var now: Date
}

/// The suggestion-level rules on top of `TherapyCheck`. Everything unknown, stale, malformed or ambiguous
/// rejects, with the reason.
enum BaysylSettingsSuggestionCheck {
    /// A suggestion older than this is not loadable (the Mac's rule: one change, then 5 to 7 days of data).
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    /// A suggestion dated further ahead than this is treated as a clock problem.
    static let maxAhead: TimeInterval = 24 * 60 * 60
    /// After a Save that used a suggestion, a suggestion for ANOTHER setting type is refused this long
    /// (one setting type at a time; the low end of "5 to 7 days of data before judging").
    static let otherKindWait: TimeInterval = 5 * 24 * 60 * 60
    /// After a Save that used a suggestion, another suggestion for the SAME type is refused this long, so two
    /// suggestions an hour apart cannot stack two 30% steps in a day.
    static let sameKindWait: TimeInterval = 24 * 60 * 60

    /// The suggestion of `kind` in the brief, if there is one (the first; `evaluate` rejects every suggestion
    /// of a brief that carries more than one entry).
    static func pick(_ kind: TherapyKind, from all: [BaysylSettingsSuggestion]) -> BaysylSettingsSuggestion? {
        all.first { $0.kind == kind }
    }

    static func evaluate(
        _ suggestion: BaysylSettingsSuggestion,
        context: BaysylSuggestionContext
    ) -> Result<TherapyReview, TherapyCheckFailure> {
        func fail(_ text: String) -> Result<TherapyReview, TherapyCheckFailure> {
            .failure(TherapyCheckFailure(reason: text))
        }
        // One setting type at a time, enforced here and not trusted from the Mac: the brief may carry exactly
        // one suggestion. With two or more entries of any kind or shape, none is loadable. (The decoder reads
        // at most six entries, and a list of two or more always decodes to two or more, so an entry beyond the
        // sixth cannot hide from this rule.)
        guard context.all.contains(suggestion) else { return fail("It is no longer in the brief.") }
        guard context.all.count == 1 else {
            return fail(
                "The brief carries \(context.all.count) suggestions. Only one suggestion, for one setting type, is "
                    + "accepted at a time, so none of them can be loaded."
            )
        }
        if let problem = suggestion.problem { return fail(problem) }
        guard let kind = suggestion.kind else { return fail("Its type must be basal, isf or cr.") }

        guard let applied = context.applied else {
            return fail("The phone's record of suggestions already saved cannot be read, so no suggestion can be loaded.")
        }
        if applied.contains(where: { $0.id == suggestion.id }) {
            return fail("It was already saved from this suggestion.")
        }
        if let wait = waitProblem(kind: kind, applied: applied, now: context.now) { return fail(wait) }

        guard let createdAt = suggestion.createdAt else { return fail("It has no createdAt time.") }
        guard context.now.timeIntervalSince(createdAt) <= maxAge else { return fail("It is more than 7 days old.") }
        guard createdAt.timeIntervalSince(context.now) <= maxAhead else { return fail("It is dated in the future.") }

        guard let stored = context.stored else {
            return fail("The saved \(kind.noteName) schedule could not be read, so the suggestion cannot be checked against it.")
        }
        guard let basis = suggestion.basis else {
            return fail("It does not say which saved schedule it was computed from (no basis), so it cannot be trusted.")
        }
        guard TherapySchedule.same(basis, stored) else {
            return fail("It was computed from a different schedule than the one saved now. It needs to be made again.")
        }
        if let mismatch = pictureProblem(stored: stored, shown: context.shownSaved, kind: kind, units: context.frame.units) {
            return fail(mismatch)
        }
        return TherapyCheck.evaluate(suggestion.steps, kind: kind, baseline: stored, frame: context.frame, limitChange: true)
    }

    /// The waiting rule after a Save that used a suggestion. A save dated after `now` (the clock moved back)
    /// counts as still waiting.
    static func waitProblem(kind: TherapyKind, applied: [BaysylAppliedSuggestion], now: Date) -> String? {
        for entry in applied {
            let wait: TimeInterval = entry.kind == kind ? sameKindWait : otherKindWait
            let elapsed: TimeInterval = now.timeIntervalSince(entry.at)
            guard elapsed < wait else { continue }
            let waitHours = Int(wait / 3600)
            if elapsed < 0 {
                return "The phone's clock is earlier than the last Save from a suggestion (\(entry.id)), so no "
                    + "suggestion can be loaded until \(waitHours) hours after it."
            }
            let agoHours = Int(elapsed / 3600)
            if entry.kind == kind {
                return "\(kind.title) suggestion \(entry.id) was saved \(agoHours) hours ago. The next "
                    + "\(kind.noteName) suggestion can be loaded \(waitHours) hours after that Save."
            }
            return "\(entry.kind.title) suggestion \(entry.id) was saved \(agoHours) hours ago. One setting "
                + "type at a time: a suggestion for another type can be loaded \(waitHours) hours after that Save."
        }
        return nil
    }

    /// The 30% rule is only as good as the schedule it is measured against. When the editor's own picture of
    /// the saved schedule is not exactly what storage holds (a stored value its wheel does not offer, which the
    /// stock editor replaces with a neighbour or its first option), a suggestion is rejected.
    static func pictureProblem(
        stored: [TherapyStep],
        shown: [TherapyStep],
        kind: TherapyKind,
        units: GlucoseUnits
    ) -> String? {
        guard !TherapySchedule.same(stored, shown) else { return nil }
        let tail = " A suggestion cannot be checked against a schedule the editor cannot show exactly."
        guard stored.count == shown.count else {
            return "The saved schedule has \(stored.count) steps and this editor shows \(shown.count)." + tail
        }
        for (saved, seen) in zip(stored, shown) {
            let same: Bool = saved.minutes == seen.minutes && abs(saved.value - seen.value) < TherapyBounds.tolerance
            if same { continue }
            let clock = TherapySchedule.clock(saved.minutes)
            let savedText = TherapyFormat.number(saved.value, minimumFractionDigits: 0, maximumFractionDigits: 4)
            let seenText = TherapyFormat.number(seen.value, minimumFractionDigits: 0, maximumFractionDigits: 4)
            let unit = kind == .isf ? "mg/dL/U" : TherapyFormat.unit(kind, units: units)
            return "At \(clock) the saved value is \(savedText) \(unit) and this editor shows \(seenText)." + tail
        }
        return "The saved schedule and this editor's picture of it differ." + tail
    }
}

/// A version from History, checked for loading: bounds, grid and the editor's options as for a suggestion, no
/// 30% rule (it was his own value). The saved schedule must be known, so the review compares with what is
/// really stored.
enum BaysylRestoreCheck {
    static func evaluate(
        _ steps: [TherapyStep],
        kind: TherapyKind,
        stored: [TherapyStep]?,
        frame: TherapyEditorFrame
    ) -> Result<TherapyReview, TherapyCheckFailure> {
        guard let stored else {
            return .failure(TherapyCheckFailure(
                reason: "The saved \(kind.noteName) schedule could not be read, so nothing can be compared or loaded."
            ))
        }
        return TherapyCheck.evaluate(steps, kind: kind, baseline: stored, frame: frame, limitChange: false)
    }
}

// MARK: - The decision at "Load into editor"

/// What the open editor looks like at one moment. Built by the editor's own state model, on the main thread.
struct BaysylEditorProbe {
    var frame: TherapyEditorFrame
    /// The saved schedule exactly as storage holds it; nil = it could not be read.
    var stored: [TherapyStep]?
    /// The saved schedule as the editor shows it.
    var shownSaved: [TherapyStep]
    /// What the editor holds now, i.e. what its Save would store.
    var current: [TherapyStep]
    /// A Save is in flight (basal: the pump has not answered yet).
    var busy: Bool
}

/// The switch, the brief's suggestions and the applied record, read together.
struct BaysylSuggestionInbox: Equatable, Sendable {
    var enabled: Bool
    var suggestions: [BaysylSettingsSuggestion]
    var applied: [BaysylAppliedSuggestion]?

    static let empty = BaysylSuggestionInbox(enabled: false, suggestions: [], applied: [])
}

/// What "Load into editor" was tapped on: the review as it was shown, and where it came from.
struct BaysylStagedLoad: Sendable {
    var load: BaysylPendingLoad
    /// The steps as the suggestion or the History version carried them (before snapping to editor options).
    var candidate: [TherapyStep]
    /// The review the user saw.
    var review: TherapyReview
    /// The suggestion exactly as it was when reviewed; nil for a restore.
    var suggestion: BaysylSettingsSuggestion?
}

/// The last gate before anything is put into an editor. Pure, so every refusal is tested. It runs every rule
/// again against the state of this moment (switch, brief, applied record, clock, stored schedule, the editor)
/// and only passes when the result is exactly the review the user saw.
enum BaysylLoadDecision {
    static func decide(
        _ staged: BaysylStagedLoad,
        inbox: BaysylSuggestionInbox,
        probe: BaysylEditorProbe,
        now: Date
    ) -> Result<TherapyReview, TherapyCheckFailure> {
        func fail(_ text: String) -> Result<TherapyReview, TherapyCheckFailure> {
            .failure(TherapyCheckFailure(reason: text))
        }
        guard inbox.enabled else { return fail("Settings suggestions is off, or the app is in safe mode.") }
        guard !probe.busy else {
            return fail("A Save is still in progress. Wait for it to finish, then open the review again.")
        }
        let kind: TherapyKind = staged.load.kind
        guard kind == probe.frame.kind, kind == staged.review.kind else {
            return fail("It is not a \(probe.frame.kind.noteName) schedule.")
        }

        let fresh: Result<TherapyReview, TherapyCheckFailure>
        switch staged.load.source {
        case .suggestion:
            guard let reviewed = staged.suggestion, reviewed.id == staged.load.sourceID else {
                return fail("The suggestion that was reviewed is not known.")
            }
            guard let current = inbox.suggestions.first(where: { $0.id == reviewed.id }) else {
                return fail("The suggestion was withdrawn while the review was open.")
            }
            guard current == reviewed, staged.candidate == reviewed.steps else {
                return fail("The suggestion changed while the review was open. Open it again.")
            }
            let context = BaysylSuggestionContext(
                all: inbox.suggestions,
                applied: inbox.applied,
                stored: probe.stored,
                shownSaved: probe.shownSaved,
                frame: probe.frame,
                now: now
            )
            fresh = BaysylSettingsSuggestionCheck.evaluate(current, context: context)
        case .restore:
            fresh = BaysylRestoreCheck.evaluate(staged.candidate, kind: kind, stored: probe.stored, frame: probe.frame)
        case .before,
             .typed:
            return fail("Only a suggestion or a version from History can be loaded.")
        }

        guard case let .success(review) = fresh else { return fresh }
        guard review == staged.review, review.steps == staged.load.steps else {
            return fail("The saved schedule or the editor changed while the review was open. Open it again.")
        }
        guard TherapyEditorMapping.fits(review.steps, frame: probe.frame) else {
            return fail("The editor cannot take these values exactly.")
        }
        return .success(review)
    }

    /// After a load: does the editor hold exactly what was reviewed?
    static func tookEffect(expected: [TherapyStep], editor: [TherapyStep]) -> Bool {
        TherapySchedule.same(expected, editor)
    }
}
