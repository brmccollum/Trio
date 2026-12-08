import Foundation
import Testing

@testable import Trio

/// Settings history, restore and suggestions: the checks every suggestion and every restore must pass on the
/// phone, the brief decoding, the history bounds, the snapshot keys, and a static check that none of the new code
/// can store a therapy setting (only the stock Save can).
@Suite("Settings suggestions tests") struct SettingsSuggestionsTests {
    // MARK: - Frames like the stock editors build them

    static let timeOptions = stride(from: 0.0, to: 86400.0, by: 1800.0).map { $0 }

    /// The basal editor's list without a pump (`stride(5, 1001, 5) / 100`).
    static let basalOptions = stride(from: 5.0, to: 1001.0, by: 5.0).map { ($0.decimal ?? .zero) / 100 }
    /// A pump driver's list: Doubles turned into Decimals, as the Provider does.
    static let pumpOptions = stride(from: 1, through: 600, by: 1).map { Decimal(Double($0) * 0.05) }
    static let crOptions = stride(from: 10.0, to: 501.0, by: 1.0).map { ($0.decimal ?? .zero) / 10 }
    static func isfOptions(_ units: GlucoseUnits) -> [Decimal] {
        PickerSettingsProvider.shared.generatePickerValues(
            from: PickerSetting(value: 100, step: 1, min: 9, max: 540, type: .glucose),
            units: units
        )
    }

    static func basalFrame(maxBasal: Decimal? = 2, options: [Decimal] = basalOptions) -> TherapyEditorFrame {
        TherapyEditorFrame(kind: .basal, timeOptions: timeOptions, valueOptions: options, maxBasal: maxBasal)
    }

    static func isfFrame(_ units: GlucoseUnits = .mgdL) -> TherapyEditorFrame {
        TherapyEditorFrame(kind: .isf, timeOptions: timeOptions, valueOptions: isfOptions(units), units: units)
    }

    static let crFrame = TherapyEditorFrame(kind: .cr, timeOptions: timeOptions, valueOptions: crOptions)

    static func d(_ text: String) -> Decimal { Decimal(string: text)! }
    static func step(_ clock: String, _ value: String) -> TherapyStep {
        TherapyStep(minutes: TherapySchedule.parseClock(clock)!, value: d(value))
    }

    /// A made-up basal schedule (nobody's real settings), with round numbers that make the arithmetic easy to
    /// follow: 0.6*3 + 0.7*3 + 1.0*3 + 0.8*4 + 0.5*9 + 0.7*2 = 16.0 U/day.
    static let basal = [
        step("00:00", "0.6"), step("03:00", "0.7"), step("06:00", "1.0"),
        step("09:00", "0.8"), step("13:00", "0.5"), step("22:00", "0.7")
    ]
    /// The same schedule with 0.05 U/h more at every step (5% to 10% up; 17.2 U/day).
    static let basalPlus = basal.map { TherapyStep(minutes: $0.minutes, value: $0.value + d("0.05")) }

    /// A fixed, made-up "now" for the suggestion rules.
    static let now = ISO8601DateFormatter().date(from: "2031-03-04T20:00:00Z")!
    static let hour: TimeInterval = 3600
    static let day: TimeInterval = 86400

    static func suggestion(
        _ id: String = "basal-a",
        type: String = "basal",
        age: TimeInterval = 3600,
        steps: [TherapyStep] = basalPlus,
        basis: [TherapyStep]? = basal
    ) -> BaysylSettingsSuggestion {
        var made = BaysylSettingsSuggestion(
            id: id, type: type, createdAt: now.addingTimeInterval(-age), reason: "made-up", steps: steps
        )
        made.basis = basis
        return made
    }

    static func context(
        _ all: [BaysylSettingsSuggestion],
        applied: [BaysylAppliedSuggestion]? = [],
        stored: [TherapyStep]? = basal,
        shown: [TherapyStep]? = nil,
        frame: TherapyEditorFrame = basalFrame(),
        now: Date = SettingsSuggestionsTests.now
    ) -> BaysylSuggestionContext {
        BaysylSuggestionContext(
            all: all, applied: applied, stored: stored, shownSaved: shown ?? stored ?? [], frame: frame, now: now
        )
    }

    static func applied(_ id: String, _ kind: TherapyKind, ago: TimeInterval) -> BaysylAppliedSuggestion {
        BaysylAppliedSuggestion(id: id, kind: kind, at: now.addingTimeInterval(-ago))
    }

    static func probe(
        stored: [TherapyStep]? = basal,
        shown: [TherapyStep]? = nil,
        current: [TherapyStep]? = nil,
        busy: Bool = false,
        frame: TherapyEditorFrame = basalFrame()
    ) -> BaysylEditorProbe {
        let picture: [TherapyStep] = shown ?? stored ?? []
        return BaysylEditorProbe(frame: frame, stored: stored, shownSaved: picture, current: current ?? picture, busy: busy)
    }

    static func reason(_ result: Result<TherapyReview, TherapyCheckFailure>) -> String? {
        if case let .failure(failure) = result { return failure.reason }
        return nil
    }

    static func check(
        _ steps: [TherapyStep],
        kind: TherapyKind = .basal,
        baseline: [TherapyStep] = basal,
        frame: TherapyEditorFrame = basalFrame(),
        limitChange: Bool = true
    ) -> Result<TherapyReview, TherapyCheckFailure> {
        TherapyCheck.evaluate(steps, kind: kind, baseline: baseline, frame: frame, limitChange: limitChange)
    }

    // MARK: - Clock

    @Test("HH:MM is parsed strictly, with no time zone") func clockParsing() {
        #expect(TherapySchedule.parseClock("00:00") == 0)
        #expect(TherapySchedule.parseClock("05:00") == 300)
        #expect(TherapySchedule.parseClock("23:30") == 1410)
        #expect(TherapySchedule.parseClock("23:59") == 1439)
        for bad in ["5:00", "24:00", "12:60", "12-00", "12:000", " 12:00", "", "ab:cd", "１２:００", "-1:00", "12:0"] {
            #expect(TherapySchedule.parseClock(bad) == nil, "\(bad) parsed")
        }
        #expect(TherapySchedule.clock(300) == "05:00")
        #expect(TherapySchedule.clock(1410) == "23:30")
    }

    @Test("Schedule times are plain minutes after midnight; the checks file cannot read a time zone") func wallClockMinutes() throws {
        // What this does and does not show: steps are wall-clock minutes and map to the editor's seconds with no
        // Date in between, and the pure checks file names no TimeZone, Calendar or DateFormatter at all, so it
        // cannot depend on the phone's zone. It does NOT drive an editor through a zone or DST change.
        let review = try? Self.check(Self.basalPlus).get()
        #expect(review?.rows.map(\.minutes) == [0, 180, 360, 540, 780, 1320])
        #expect(TherapyEditorMapping.items(Self.basal).map(\.time) == [0, 10800, 21600, 32400, 46800, 79200])
        let checks = try Self.code(Self.source("Trio/Sources/Modules/Baysyl/SettingsSuggestions.swift"))
        for word in ["TimeZone", "Calendar", "DateFormatter", "Date()"] {
            #expect(!checks.contains(word), "the checks file mentions \(word)")
        }
    }

    // MARK: - A valid suggestion

    @Test("A small basal raise passes, with old -> new, percent and daily totals") func validBasal() throws {
        let new = Self.basalPlus
        let review = try Self.check(new).get()
        #expect(review.steps == new)
        // 0.6->0.65 8.3%, 0.7->0.75 7.1%, 1.0->1.05 5%, 0.8->0.85 6.25%, 0.5->0.55 10%, 0.7->0.75 7.1%
        #expect(review.rows.map(\.percent) == [8, 7, 5, 6, 10, 7])
        #expect(review.rows.first?.old == Self.d("0.6"))
        #expect(review.oldTotal == Self.d("16"))
        // 0.65*3 + 0.75*3 + 1.05*3 + 0.85*4 + 0.55*9 + 0.75*2 = 17.2
        #expect(review.newTotal == Self.d("17.2"))
    }

    @Test("A review lists a removed or added step with the value in force") func addedAndRemovedRows() throws {
        let new = [
            Self.step("00:00", "0.6"),
            Self.step("03:00", "0.7"),
            Self.step("04:00", "0.75"),
            Self.step("06:00", "1.0"),
            Self.step("09:00", "0.8"),
            Self.step("13:00", "0.5")
        ]
        let review = try Self.check(new, baseline: Self.basal + []).get()
        let at4 = try #require(review.rows.first { $0.minutes == 240 })
        #expect(at4.old == Self.d("0.7") && at4.new == Self.d("0.75"))
        // 22:00 was removed: the 13:00 value now runs on, 0.7 -> 0.5 (-29%).
        let at22 = try #require(review.rows.first { $0.minutes == 1320 })
        #expect(at22.old == Self.d("0.7") && at22.new == Self.d("0.5") && at22.percent == -29)
    }

    // MARK: - The 30% rule

    @Test("Each value may move 30%, not more, either way") func thirtyPercent() {
        let flat = [Self.step("00:00", "0.5")]
        #expect(Self.reason(Self.check([Self.step("00:00", "0.65")], baseline: flat)) == nil) // +30%
        #expect(Self.reason(Self.check([Self.step("00:00", "0.35")], baseline: flat)) == nil) // -30%
        let up = Self.reason(Self.check([Self.step("00:00", "0.7")], baseline: flat))
        #expect(up?.contains("+40%") == true && up?.contains("30%") == true)
        let down = Self.reason(Self.check([Self.step("00:00", "0.3")], baseline: flat))
        #expect(down?.contains("-40%") == true)
    }

    @Test("The 30% rule holds at every half hour: a removed or added step cannot slip past it") func thirtyPercentEverySlot() {
        // Dropping the 13:00 step lets 0.8 run 13:00-22:00 where 0.5 was: +60%.
        var removed = Self.basal
        removed.remove(at: 4)
        let reason = Self.reason(Self.check(removed))
        #expect(reason?.hasPrefix("At 13:00") == true)

        // A new step at 04:00 of 1.0 where 0.7 was: +43%.
        var added = Self.basal
        added.insert(Self.step("04:00", "1.0"), at: 2)
        #expect(Self.reason(Self.check(added))?.hasPrefix("At 04:00") == true)
    }

    @Test("A suggestion needs a saved schedule to compare with") func needsBaseline() {
        #expect(Self.reason(Self.check([Self.step("00:00", "0.5")], baseline: [])) != nil)
        #expect(Self.reason(Self.check([Self.step("00:00", "0.5")], baseline: [Self.step("01:00", "0.5")])) != nil)
    }

    // MARK: - Grid, order, count

    @Test("Times must be on the 30-minute grid and inside the day") func grid() {
        var off = Self.basal
        off[1] = TherapyStep(minutes: 195, value: Self.d("0.7"))
        #expect(Self.reason(Self.check(off))?.contains("grid") == true)
        var late = Self.basal
        late[5] = TherapyStep(minutes: 1440, value: Self.d("0.7"))
        #expect(Self.reason(Self.check(late))?.contains("grid") == true)
        var negative = Self.basal
        negative[1] = TherapyStep(minutes: -30, value: Self.d("0.7"))
        #expect(Self.reason(Self.check(negative)) != nil)
    }

    @Test("The first step is at 00:00") func firstAtMidnight() {
        let reason = Self.reason(Self.check(Array(Self.basal.dropFirst())))
        #expect(reason == "The first step must start at 00:00.")
    }

    @Test("No duplicate times, no reordering") func orderAndDuplicates() {
        var duplicate = Self.basal
        duplicate.insert(Self.step("03:00", "0.75"), at: 2)
        #expect(Self.reason(Self.check(duplicate))?.hasPrefix("Two steps start at 03:00") == true)
        var swapped = Self.basal
        swapped.swapAt(1, 2)
        #expect(Self.reason(Self.check(swapped))?.contains("not in time order") == true)
    }

    @Test("At most the editor's 48 steps") func stepCount() {
        let base = [Self.step("00:00", "1")]
        let full = (0 ..< 48).map { TherapyStep(minutes: $0 * 30, value: $0 % 2 == 0 ? Self.d("0.8") : Self.d("0.85")) }
        #expect(Self.reason(Self.check(full, baseline: base)) == nil)
        var frame = Self.basalFrame()
        frame.maxSteps = 47
        #expect(Self.reason(Self.check(full, baseline: base, frame: frame))?.contains("47") == true)
        #expect(Self.reason(Self.check([], baseline: base)) == "It has no steps.")
    }

    // MARK: - Values

    @Test("NaN, zero, negative and huge values are rejected") func badNumbers() {
        let flat = [Self.step("00:00", "0.5")]
        for value in [Decimal.nan, 0, -1, Self.d("100000")] {
            #expect(Self.reason(Self.check([TherapyStep(minutes: 0, value: value)], baseline: flat)) != nil, "\(value)")
        }
    }

    @Test("A value between two editor options is rejected, never rounded") func notAnOption() {
        let reason = Self.reason(Self.check([Self.step("00:00", "0.525")], baseline: [Self.step("00:00", "0.5")]))
        #expect(reason?.contains("not a value the editor offers") == true)
        #expect(
            Self
                .reason(
                    Self
                        .check(
                            [Self.step("00:00", "50.5")],
                            kind: .isf,
                            baseline: [Self.step("00:00", "50")],
                            frame: Self.isfFrame()
                        )
                ) !=
                nil
        )
        #expect(
            Self
                .reason(
                    Self
                        .check([Self.step("00:00", "7.05")], kind: .cr, baseline: [Self.step("00:00", "7")], frame: Self.crFrame)
                ) != nil
        )
    }

    @Test("A pump's Double-made options are matched, and the loaded value is that exact option") func pumpOptions() throws {
        let frame = Self.basalFrame(options: Self.pumpOptions)
        let review = try Self.check([Self.step("00:00", "0.55")], baseline: [Self.step("00:00", "0.5")], frame: frame).get()
        let loaded = try #require(review.steps.first?.value)
        #expect(Self.pumpOptions.contains(loaded))
        // The stock editor finds it with firstIndex(of:), as it does for a value picked on the wheel.
        #expect(Self.pumpOptions.firstIndex(of: TherapyEditorMapping.items(review.steps)[0].value) != nil)
    }

    @Test("Absolute bounds: basal 0.05 to the pump's max basal, ISF 15-400, CR 2-150") func bounds() {
        let basalBase = [Self.step("00:00", "1.8")]
        #expect(Self.reason(Self.check([Self.step("00:00", "2")], baseline: basalBase)) == nil)
        #expect(Self.reason(Self.check([Self.step("00:00", "2.05")], baseline: basalBase))?.contains("outside") == true)
        #expect(
            Self
                .reason(Self.check([Self.step("00:00", "2")], baseline: basalBase, frame: Self.basalFrame(maxBasal: nil))) != nil
        )

        // Options exist below and above the bounds; the bounds still hold, for a restore too.
        #expect(Self.reason(Self.check(
            [Self.step("00:00", "14")],
            kind: .isf,
            baseline: [Self.step("00:00", "15")],
            frame: Self.isfFrame(),
            limitChange: false
        ))?.contains("outside") == true)
        #expect(
            Self
                .reason(
                    Self
                        .check(
                            [Self.step("00:00", "401")],
                            kind: .isf,
                            baseline: [Self.step("00:00", "380")],
                            frame: Self.isfFrame()
                        )
                )?
                .contains("outside") == true
        )
        #expect(
            Self
                .reason(
                    Self
                        .check([Self.step("00:00", "1.9")], kind: .cr, baseline: [Self.step("00:00", "2")], frame: Self.crFrame)
                )?
                .contains("outside") == true
        )
        #expect(
            Self
                .reason(
                    Self.check([Self.step("00:00", "2")], kind: .cr, baseline: [Self.step("00:00", "2.2")], frame: Self.crFrame)
                ) ==
                nil
        )
    }

    @Test("A restore is exempt from the 30% rule but not from anything else") func restore() {
        let big = [Self.step("00:00", "1.5")]
        #expect(Self.reason(Self.check(big, baseline: [Self.step("00:00", "0.5")], limitChange: false)) == nil)
        #expect(Self.reason(Self.check(big, baseline: [Self.step("00:00", "0.5")], limitChange: true)) != nil)
        #expect(
            Self
                .reason(Self.check([Self.step("00:00", "2.5")], baseline: [Self.step("00:00", "0.5")], limitChange: false)) != nil
        )
        #expect(
            Self
                .reason(Self.check([Self.step("01:00", "0.5")], baseline: [Self.step("00:00", "0.5")], limitChange: false)) != nil
        )
        // A restore works even when nothing is saved yet.
        #expect(Self.reason(Self.check(big, baseline: [], limitChange: false)) == nil)
    }

    @Test("One type per action: a schedule of another kind is refused") func kindMismatch() {
        let reason = Self.reason(Self.check([Self.step("00:00", "50")], kind: .isf, frame: Self.basalFrame()))
        #expect(reason?.contains("basal editor") == true)
    }

    @Test("A schedule equal to the saved one is not loadable") func sameAsSaved() {
        #expect(Self.reason(Self.check(Self.basal))?.contains("nothing to change") == true)
        #expect(Self.reason(Self.check(Self.basal, limitChange: false))?.contains("nothing to change") == true)
    }

    @Test(
        "ISF with mmol/L on screen: a restore snaps to the option showing the same mmol/L; a suggestion is never rounded"
    ) func mmol() throws {
        let frame = Self.isfFrame(.mmolL)
        let missing = try #require((100 ... 400).map { Decimal($0) }.first { !frame.valueOptions.contains($0) })
        let review = try Self.check(
            [TherapyStep(minutes: 0, value: missing)],
            kind: .isf,
            baseline: [Self.step("00:00", "300")],
            frame: frame,
            limitChange: false
        ).get()
        let loaded = try #require(review.steps.first?.value)
        #expect(frame.valueOptions.contains(loaded))
        #expect(loaded.asMmolL == missing.asMmolL)
        #expect(TherapyFormat.withUnit(Self.d("54"), kind: .isf, units: .mmolL) == "3.0 mmol/L/U")

        // The same value as a suggestion (30% rule on): not an option, so rejected, not rounded.
        let near = try #require(frame.valueOptions.min(by: { abs($0 - missing) < abs($1 - missing) }))
        let rounded = Self.reason(Self.check(
            [TherapyStep(minutes: 0, value: missing)], kind: .isf, baseline: [TherapyStep(minutes: 0, value: near)], frame: frame
        ))
        #expect(rounded?.contains("not a value the editor offers") == true)

        // A suggestion made of real options passes with mmol/L on screen, and the 30% rule still holds.
        let base = try #require(frame.valueOptions.first { $0 >= 100 })
        let limit: Decimal = base * Self.d("1.2")
        let up = try #require(frame.valueOptions.first { $0 > base && $0 <= limit })
        let accepted = try Self.check(
            [TherapyStep(minutes: 0, value: up)], kind: .isf, baseline: [TherapyStep(minutes: 0, value: base)], frame: frame
        ).get()
        #expect(accepted.steps == [TherapyStep(minutes: 0, value: up)])
        let farLimit: Decimal = base * Self.d("1.5")
        let far = try #require(frame.valueOptions.first { $0 > farLimit })
        #expect(Self.reason(Self.check(
            [TherapyStep(minutes: 0, value: far)], kind: .isf, baseline: [TherapyStep(minutes: 0, value: base)], frame: frame
        ))?.contains("30%") == true)
    }

    @Test(
        "Saved in mg/dL, opened with mmol/L on screen: the 30% rule is measured against what is stored, or not at all"
    ) func storedNotOnTheWheel() throws {
        // The stock ISF editor shows a stored value its mmol/L wheel does not offer as the closest option. A
        // suggestion must not be measured against that stand-in.
        let frame = Self.isfFrame(.mmolL)
        let stored = try #require((25 ... 80).map { Decimal($0) }.first { !frame.valueOptions.contains($0) })
        let index = try #require(frame.valueOptions.findClosestIndex(to: stored))
        let shown: Decimal = frame.valueOptions[index]
        #expect(shown != stored)
        // A value exactly 30% under the stand-in if there is such an option, else the nearest option to that.
        let target: Decimal = shown * Self.d("0.7")
        let new = try #require(frame.valueOptions.min(by: { abs($0 - target) < abs($1 - target) }))
        let made = Self.suggestion(
            "isf-a", type: "isf",
            steps: [TherapyStep(minutes: 0, value: new)],
            basis: [TherapyStep(minutes: 0, value: stored)]
        )
        let outcome = BaysylSettingsSuggestionCheck.evaluate(made, context: Self.context(
            [made],
            stored: [TherapyStep(minutes: 0, value: stored)],
            shown: [TherapyStep(minutes: 0, value: shown)],
            frame: frame
        ))
        #expect(Self.reason(outcome)?.contains("cannot show exactly") == true)

        // The synthetic numbers of the review: stored 31, shown 30, suggested 21 is -30% of 30 but -32% of 31.
        let direct = Self.reason(Self.check(
            [Self.step("00:00", "21")], kind: .isf, baseline: [Self.step("00:00", "31")], frame: Self.isfFrame()
        ))
        #expect(direct?.contains("-32%") == true)
        // The same on the basal side: a stored rate the pump's list lacks shows as the first option (0.05).
        let basalOutcome = BaysylSettingsSuggestionCheck.evaluate(Self.suggestion(), context: Self.context(
            [Self.suggestion()], shown: [Self.step("00:00", "0.05")] + Array(Self.basal.dropFirst())
        ))
        #expect(Self.reason(basalOutcome)?.contains("At 00:00 the saved value is 0.6") == true)
    }

    // MARK: - Mapping into the editor

    @Test("Mapping gives the editor's own items: grid times, exact option values") func mapping() throws {
        let new = [Self.step("00:00", "0.45"), Self.step("07:00", "1.15"), Self.step("19:00", "0.95")]
        let review = try Self.check(
            new,
            baseline: [Self.step("00:00", "0.4"), Self.step("07:00", "1.1"), Self.step("19:00", "0.9")]
        ).get()
        let items = TherapyEditorMapping.items(review.steps)
        #expect(TherapyEditorMapping.fits(review.steps, frame: Self.basalFrame()))
        #expect(!TherapyEditorMapping.fits([Self.step("00:00", "0.525")], frame: Self.basalFrame()))
        #expect(!TherapyEditorMapping.fits([TherapyStep(minutes: 15, value: Self.d("0.5"))], frame: Self.basalFrame()))
        #expect(!TherapyEditorMapping.fits([TherapyStep(minutes: Int.max, value: Self.d("0.5"))], frame: Self.basalFrame()))
        #expect(items.map(\.time) == [0, 25200, 68400])
        for item in items {
            #expect(Self.timeOptions.contains(item.time))
            #expect(Self.basalOptions.firstIndex(of: item.value) != nil)
        }
        #expect(TherapyEditorMapping.steps(items) == review.steps)
        let fromIndices = TherapyEditorMapping.steps(
            indices: [(time: 0, value: 9), (time: 99, value: 0), (time: 10, value: 9999)],
            timeOptions: Self.timeOptions,
            valueOptions: Self.basalOptions
        )
        // Index 9 of the basal list is 0.50 (0.05 steps from 0.05).
        #expect(fromIndices == [Self.step("00:00", "0.5")])
    }

    // MARK: - Brief decoding

    static func briefData(_ suggestions: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["v": 1, "headline": "h", "suggestions": suggestions])
    }

    static let goodEntry: [String: Any] = [
        "id": "basal-x1", "type": "basal", "createdAt": "2031-03-04T10:00:00-08:00",
        "reason": "Made-up reason for a test.",
        "steps": [["start": "00:00", "value": 0.4], ["start": "07:00", "value": 1.0]]
    ]

    static let goodEntryWithBasis: [String: Any] = {
        var copy = goodEntry
        copy["basis"] = [["start": "00:00", "value": 0.4], ["start": "07:00", "value": 1.1]]
        return copy
    }()

    @Test("The brief carries suggestions, decoded defensively and kept through the stored copy") func briefDecoding() throws {
        let brief = try BaysylBriefDecoder.decode(Self.briefData([Self.goodEntry])).get()
        let suggestion = try #require(brief.suggestions?.first)
        #expect(suggestion.problem == nil && suggestion.kind == .basal && suggestion.id == "basal-x1")
        #expect(suggestion.steps == [Self.step("00:00", "0.4"), Self.step("07:00", "1")])
        // The offset is honoured: 10:00 at -08:00 is 18:00 UTC, whatever zone the phone is in.
        #expect(suggestion.createdAt == ISO8601DateFormatter().date(from: "2031-03-04T18:00:00Z"))
        #expect(suggestion.basis == nil)
        let stored = try JSONDecoder().decode(BaysylBrief.self, from: JSONEncoder().encode(brief))
        #expect(stored == brief)
        let withBasis = try BaysylBriefDecoder.decode(Self.briefData([Self.goodEntryWithBasis])).get()
        #expect(withBasis.suggestions?.first?.problem == nil)
        #expect(withBasis.suggestions?.first?.basis == [Self.step("00:00", "0.4"), Self.step("07:00", "1.1")])
        let storedAgain = try JSONDecoder().decode(BaysylBrief.self, from: JSONEncoder().encode(withBasis))
        #expect(storedAgain == withBasis)

        // Wrong shapes never break the brief.
        for junk: Any in ["x", 5, ["a": 1], NSNull()] {
            let other = try BaysylBriefDecoder.decode(Self.briefData(junk)).get()
            #expect(other.headline == "h")
        }
        let none = try BaysylBriefDecoder.decode(JSONSerialization.data(withJSONObject: ["v": 1, "headline": "h"])).get()
        #expect(none.suggestions == nil)
        // At most six entries are read.
        let many = try BaysylBriefDecoder.decode(Self.briefData(Array(repeating: Self.goodEntry, count: 9))).get()
        #expect(many.suggestions?.count == 6)
    }

    @Test("Malformed entries are kept with a problem, never loadable") func malformedEntries() throws {
        func entry(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var copy = Self.goodEntry
            change(&copy)
            return copy
        }
        let cases: [Any] = [
            "not an object",
            entry { $0["id"] = "a b" },
            entry { $0["id"] = "<script>" },
            entry { $0["id"] = String(repeating: "x", count: 41) },
            entry { $0.removeValue(forKey: "id") },
            entry { $0["type"] = "target" },
            entry { $0.removeValue(forKey: "steps") },
            entry { $0["steps"] = [["start": "5:00", "value": 0.5]] },
            entry { $0["steps"] = [["start": "00:00", "value": "0.5"]] },
            entry { $0["steps"] = [["start": "00:00", "value": true]] },
            entry { $0["steps"] = [["start": "00:00", "value": 1E300]] },
            entry { $0["steps"] = [["start": "00:00", "value": -0.5]] },
            entry { $0["steps"] = [["start": "00:00"]] },
            entry { $0["steps"] = ["x"] },
            entry { $0["steps"] = (0 ..< 49).map { ["start": TherapySchedule.clock($0 * 30), "value": 0.5] as [String: Any] } }
        ]
        let basisCases: [Any] = [
            Self.goodEntryWithBasis.merging(["basis": "x"]) { _, new in new },
            Self.goodEntryWithBasis.merging(["basis": NSNull()]) { _, new in new },
            Self.goodEntryWithBasis.merging(["basis": [["start": "0:00", "value": 0.5]]]) { _, new in new },
            Self.goodEntryWithBasis.merging(["basis": [["start": "00:00", "value": "0.5"]]]) { _, new in new },
            Self.goodEntryWithBasis.merging(
                ["basis": (0 ..< 49).map { ["start": TherapySchedule.clock($0 * 30), "value": 0.5] as [String: Any] }]
            ) { _, new in new }
        ]
        // Every case is decoded on its own, so none can fall off the end of the six-entry read.
        var seen = 0
        for one in cases + basisCases {
            let list = try #require(try BaysylBriefDecoder.decode(Self.briefData([one])).get().suggestions)
            let suggestion = try #require(list.first)
            #expect(list.count == 1)
            #expect(suggestion.problem != nil, "\(suggestion)")
            let outcome = BaysylSettingsSuggestionCheck.evaluate(suggestion, context: Self.context([suggestion]))
            #expect(Self.reason(outcome) != nil)
            seen += 1
        }
        #expect(seen == 20)
        // 0.55 arrives as 0.55, not 0.55000000000000004.
        #expect(BaysylSettingsSuggestionDecoder.decimal(NSNumber(value: 0.55)) == Self.d("0.55"))
    }

    // MARK: - Suggestion-level rules

    static func outcome(
        _ suggestion: BaysylSettingsSuggestion,
        _ context: BaysylSuggestionContext? = nil
    ) -> String? {
        reason(BaysylSettingsSuggestionCheck.evaluate(suggestion, context: context ?? Self.context([suggestion])))
    }

    @Test("One setting type at a time: a brief with more than one suggestion offers none") func oneSuggestionOnly() throws {
        let good = Self.suggestion()
        #expect(Self.outcome(good) == nil)

        // Basal, ISF and carb ratio together: all three are refused, each in its own editor.
        let isf = Self.suggestion("isf-a", type: "isf", steps: [Self.step("00:00", "44")], basis: [Self.step("00:00", "40")])
        let ratio = Self.suggestion("cr-a", type: "cr", steps: [Self.step("00:00", "11")], basis: [Self.step("00:00", "10")])
        let three = [good, isf, ratio]
        #expect(Self.outcome(good, Self.context(three))?.contains("3 suggestions") == true)
        let isfContext = Self.context(three, stored: [Self.step("00:00", "40")], frame: Self.isfFrame())
        #expect(Self.outcome(isf, isfContext)?.contains("none of them can be loaded") == true)
        let ratioContext = Self.context(three, stored: [Self.step("00:00", "10")], frame: Self.crFrame)
        #expect(Self.outcome(ratio, ratioContext)?.contains("none of them can be loaded") == true)
        // On its own each of the two would pass: the refusal above is the one-at-a-time rule, nothing else.
        #expect(Self.outcome(isf, Self.context([isf], stored: [Self.step("00:00", "40")], frame: Self.isfFrame())) == nil)
        #expect(Self.outcome(ratio, Self.context([ratio], stored: [Self.step("00:00", "10")], frame: Self.crFrame)) == nil)

        // Two of one kind, and a good one next to a malformed one: also none.
        #expect(Self.outcome(good, Self.context([good, good]))?.contains("2 suggestions") == true)
        var junk = Self.suggestion("junk", type: "target")
        junk.problem = "Its type must be basal, isf or cr."
        #expect(Self.outcome(good, Self.context([good, junk]))?.contains("2 suggestions") == true)
        // Not in the brief at all (withdrawn).
        #expect(Self.outcome(good, Self.context([]))?.contains("no longer in the brief") == true)
        #expect(BaysylSettingsSuggestionCheck.pick(.isf, from: [good]) == nil)
        #expect(BaysylSettingsSuggestionCheck.pick(.basal, from: [isf, good]) == good)
    }

    @Test("A second suggestion of a kind cannot hide behind the six-entry read") func duplicateBeyondTheCap() throws {
        // Valid basal first, five unrelated or malformed entries, a second basal seventh.
        var entries: [Any] = [Self.goodEntryWithBasis]
        entries += ["x", 5, ["id": "q"], ["type": "isf"], NSNull()] as [Any]
        var second = Self.goodEntryWithBasis
        second["id"] = "basal-second"
        entries.append(second)
        let decoded = try #require(try BaysylBriefDecoder.decode(Self.briefData(entries)).get().suggestions)
        #expect(decoded.count == 6)
        let first = try #require(decoded.first)
        #expect(first.problem == nil)
        let stored = [Self.step("00:00", "0.4"), Self.step("07:00", "1.1")]
        var whenMade = first
        whenMade.createdAt = Self.now.addingTimeInterval(-Self.hour)
        let all = [whenMade] + Array(decoded.dropFirst())
        #expect(Self.outcome(whenMade, Self.context(all, stored: stored))?.contains("6 suggestions") == true)
        // Alone it would pass: so position 7 no longer decides.
        #expect(Self.outcome(whenMade, Self.context([whenMade], stored: stored)) == nil)
        // The same with the second basal sixth.
        let sixth = Array(entries.prefix(5)) + [second]
        let decodedSixth = try #require(try BaysylBriefDecoder.decode(Self.briefData(sixth)).get().suggestions)
        #expect(Self.outcome(whenMade, Self.context([whenMade] + Array(decodedSixth.dropFirst()), stored: stored)) != nil)
    }

    @Test("An applied suggestion is never loadable again, whatever was saved since") func replay() {
        let good = Self.suggestion()
        #expect(
            Self.outcome(good, Self.context([good], applied: [Self.applied("basal-a", .basal, ago: 6 * Self.day)]))?
                .contains("already") == true
        )
        // A, then B of the same kind, then A again.
        let aThenB = [Self.applied("basal-a", .basal, ago: 6 * Self.day), Self.applied("basal-b", .basal, ago: 3 * Self.day)]
        #expect(Self.outcome(good, Self.context([good], applied: aThenB))?.contains("already") == true)
        // A, then a suggestion of another kind, then A again.
        let aThenIsf = [Self.applied("basal-a", .basal, ago: 6.5 * Self.day), Self.applied("isf-b", .isf, ago: 6 * Self.day)]
        #expect(Self.outcome(good, Self.context([good], applied: aThenIsf))?.contains("already") == true)
        // An id applied under another kind is refused too: ids are one namespace.
        #expect(
            Self.outcome(good, Self.context([good], applied: [Self.applied("basal-a", .cr, ago: 6 * Self.day)]))?
                .contains("already") == true
        )
        // The record cannot be read: nothing is loadable.
        #expect(Self.outcome(good, Self.context([good], applied: nil))?.contains("cannot be read") == true)

        // The list itself: bounded, newest kept, one entry per id.
        var list: [BaysylAppliedSuggestion] = []
        for index in 0 ..< 60 {
            list = BaysylAppliedLog.adding(Self.applied("s-\(index)", .basal, ago: Double(1000 - index)), to: list)
        }
        list = BaysylAppliedLog.adding(Self.applied("s-59", .isf, ago: 0), to: list)
        #expect(list.count == BaysylAppliedLog.limit)
        #expect(list.first?.id == "s-10" && list.last?.id == "s-59" && list.last?.kind == .isf)
        #expect(BaysylAppliedLog.decode(Data("junk".utf8)) == nil)
        #expect(BaysylAppliedLog.decode(Data(count: BaysylAppliedLog.maxBytes + 1)) == nil)
    }

    @Test("After a Save from a suggestion the next one waits: 5 days for another type, 24 hours for the same") func waiting() {
        let good = Self.suggestion()
        func with(_ entry: BaysylAppliedSuggestion) -> String? {
            Self.outcome(good, Self.context([good], applied: [entry]))
        }
        #expect(with(Self.applied("isf-b", .isf, ago: 2 * Self.day))?.contains("One setting type at a time") == true)
        #expect(with(Self.applied("isf-b", .isf, ago: 5 * Self.day - 60)) != nil)
        #expect(with(Self.applied("isf-b", .isf, ago: 5 * Self.day)) == nil)
        #expect(with(Self.applied("cr-b", .cr, ago: 10 * 60))?.contains("Carb ratio suggestion cr-b") == true)
        #expect(with(Self.applied("basal-z", .basal, ago: 2 * Self.hour))?.contains("24 hours") == true)
        #expect(with(Self.applied("basal-z", .basal, ago: 24 * Self.hour)) == nil)
        // A Save dated after now (the phone's clock went back): still waiting.
        #expect(with(Self.applied("basal-z", .basal, ago: -Self.hour))?.contains("clock") == true)
    }

    @Test("Stale, future, undated; no basis, another basis; saved schedule unknown") func staleAndBasis() {
        #expect(Self.outcome(Self.suggestion(age: 8 * Self.day))?.contains("7 days") == true)
        #expect(Self.outcome(Self.suggestion(age: 7 * Self.day - 60)) == nil)
        #expect(Self.outcome(Self.suggestion(age: -2 * Self.day))?.contains("future") == true)
        var undated = Self.suggestion()
        undated.createdAt = nil
        #expect(Self.outcome(undated)?.contains("createdAt") == true)

        #expect(Self.outcome(Self.suggestion(basis: nil))?.contains("no basis") == true)
        // Computed while 13:00 was 0.5; he has since set 13:00 to 0.7 by hand. Still inside 30%, still refused.
        var edited = Self.basal
        edited[4] = Self.step("13:00", "0.7")
        let good = Self.suggestion()
        #expect(Self.outcome(good, Self.context([good], stored: edited))?.contains("different schedule") == true)
        #expect(Self.outcome(good, Self.context([good], stored: nil))?.contains("could not be read") == true)
        // A basis with pump-made (Double) values still matches the stored schedule.
        let noisy = Self.basal.map { step -> TherapyStep in
            let asDouble: Double = NSDecimalNumber(decimal: step.value).doubleValue
            return TherapyStep(minutes: step.minutes, value: Decimal(asDouble))
        }
        #expect(Self.outcome(good, Self.context([good], stored: noisy)) == nil)
        // Over 30% is still refused with everything else in order.
        let big = Self.suggestion(steps: Self.basal.map { TherapyStep(minutes: $0.minutes, value: $0.value * 2) })
        #expect(Self.outcome(big)?.contains("30%") == true)
    }

    // MARK: - The decision at "Load into editor"

    static func stage(
        _ suggestion: BaysylSettingsSuggestion,
        _ context: BaysylSuggestionContext? = nil
    ) throws -> BaysylStagedLoad {
        let review = try BaysylSettingsSuggestionCheck.evaluate(suggestion, context: context ?? Self.context([suggestion])).get()
        return BaysylStagedLoad(
            load: BaysylPendingLoad(kind: review.kind, steps: review.steps, source: .suggestion, sourceID: suggestion.id),
            candidate: suggestion.steps,
            review: review,
            suggestion: suggestion
        )
    }

    static func stageRestore(_ steps: [TherapyStep], stored: [TherapyStep]? = basal) throws -> BaysylStagedLoad {
        let review = try BaysylRestoreCheck.evaluate(steps, kind: .basal, stored: stored, frame: basalFrame()).get()
        return BaysylStagedLoad(
            load: BaysylPendingLoad(kind: .basal, steps: review.steps, source: .restore, restoredFrom: now),
            candidate: steps,
            review: review,
            suggestion: nil
        )
    }

    static func inbox(
        _ suggestions: [BaysylSettingsSuggestion],
        enabled: Bool = true,
        applied: [BaysylAppliedSuggestion]? = []
    ) -> BaysylSuggestionInbox {
        BaysylSuggestionInbox(enabled: enabled, suggestions: suggestions, applied: applied)
    }

    static func decide(
        _ staged: BaysylStagedLoad,
        _ inbox: BaysylSuggestionInbox,
        _ probe: BaysylEditorProbe = SettingsSuggestionsTests.probe(),
        now: Date = SettingsSuggestionsTests.now
    ) -> String? {
        reason(BaysylLoadDecision.decide(staged, inbox: inbox, probe: probe, now: now))
    }

    @Test("Load: a reviewed suggestion loads only if every rule still passes at the tap") func loadDecisionSuggestion() throws {
        let good = Self.suggestion()
        let staged = try Self.stage(good)
        let passed = try BaysylLoadDecision.decide(staged, inbox: Self.inbox([good]), probe: Self.probe(), now: Self.now).get()
        #expect(passed == staged.review && passed.steps == Self.basalPlus)

        // Switched off or safe mode while the review was open.
        #expect(Self.decide(staged, Self.inbox([good], enabled: false))?.contains("off") == true)
        // A Save is in flight (basal waiting for the pump).
        #expect(Self.decide(staged, Self.inbox([good]), Self.probe(busy: true))?.contains("Save is still in progress") == true)
        // Withdrawn by the Mac while the review was open.
        #expect(Self.decide(staged, Self.inbox([]))?.contains("withdrawn") == true)
        // Replaced by other values under the same id.
        var other = good
        other.steps[0] = Self.step("00:00", "0.7")
        #expect(Self.decide(staged, Self.inbox([other]))?.contains("changed") == true)
        // A second suggestion arrived.
        let isf = Self.suggestion("isf-a", type: "isf")
        #expect(Self.decide(staged, Self.inbox([good, isf]))?.contains("2 suggestions") == true)
        // It passed seven days while the sheet was open.
        #expect(
            Self.decide(staged, Self.inbox([good]), now: Self.now.addingTimeInterval(7 * Self.day))?
                .contains("7 days") == true
        )
        // It was applied meanwhile, or the applied record became unreadable.
        #expect(
            Self.decide(staged, Self.inbox([good], applied: [Self.applied("basal-a", .basal, ago: 0)]))?
                .contains("already") == true
        )
        #expect(Self.decide(staged, Self.inbox([good], applied: nil)) != nil)
        // The stored schedule changed, or can no longer be read, or the pump's max basal is unknown now.
        var edited = Self.basal
        edited[4] = Self.step("13:00", "0.55")
        #expect(Self.decide(staged, Self.inbox([good]), Self.probe(stored: edited)) != nil)
        #expect(Self.decide(staged, Self.inbox([good]), Self.probe(stored: nil)) != nil)
        #expect(
            Self.decide(staged, Self.inbox([good]), Self.probe(frame: Self.basalFrame(maxBasal: nil)))?
                .contains("maximum basal is not known") == true
        )
        // The pump's limit dropped under a reviewed value.
        #expect(
            Self.decide(staged, Self.inbox([good]), Self.probe(frame: Self.basalFrame(maxBasal: 1)))?
                .contains("outside") == true
        )
        // The editor is another kind.
        #expect(Self.decide(staged, Self.inbox([good]), Self.probe(frame: Self.isfFrame())) != nil)
        // A staged load whose steps are not the reviewed ones.
        var tampered = staged
        tampered.load.steps = Self.basal
        #expect(Self.decide(tampered, Self.inbox([good])) != nil)
    }

    @Test("Load: a History version loads only against the schedule it was reviewed against") func loadDecisionRestore() throws {
        let old = [Self.step("00:00", "1.5")]
        let staged = try Self.stageRestore(old)
        let passed = try BaysylLoadDecision.decide(staged, inbox: Self.inbox([]), probe: Self.probe(), now: Self.now).get()
        #expect(passed.steps == old)
        #expect(Self.decide(staged, Self.inbox([], enabled: false))?.contains("off") == true)
        #expect(Self.decide(staged, Self.inbox([]), Self.probe(busy: true)) != nil)
        // Saved schedule changed since the review: the old -> new he saw is no longer true.
        var edited = Self.basal
        edited[0] = Self.step("00:00", "0.65")
        #expect(
            Self.decide(staged, Self.inbox([]), Self.probe(stored: edited))?
                .contains("changed while the review was open") == true
        )
        #expect(Self.decide(staged, Self.inbox([]), Self.probe(stored: nil))?.contains("could not be read") == true)
        #expect(Self.reason(BaysylRestoreCheck.evaluate(old, kind: .basal, stored: nil, frame: Self.basalFrame())) != nil)
        // An unsaved-typed source can never be loaded.
        var typed = staged
        typed.load.source = .typed
        #expect(Self.decide(typed, Self.inbox([])) != nil)

        #expect(BaysylLoadDecision.tookEffect(expected: old, editor: old))
        #expect(!BaysylLoadDecision.tookEffect(expected: old, editor: [Self.step("00:00", "0.05")]))
        #expect(!BaysylLoadDecision.tookEffect(expected: old, editor: []))
    }

    // MARK: - The real stock state models take a load exactly

    @Test(
        "ISF editor (mg/dL): loaded items become exactly the reviewed steps; a value off the wheel is caught"
    ) func isfModelRoundTrip() throws {
        let model = ISFEditor.StateModel()
        let probe = model.baysylProbe(fresh: false)
        #expect(probe.frame.kind == .isf && probe.stored == nil && !probe.busy)
        let wanted = [Self.step("00:00", "40"), Self.step("06:30", "36"), Self.step("19:00", "52")]
        let review = try BaysylRestoreCheck.evaluate(wanted, kind: .isf, stored: [Self.step("00:00", "40")], frame: probe.frame)
            .get()
        #expect(TherapyEditorMapping.fits(review.steps, frame: probe.frame))
        model.updateFromTherapyItems(TherapyEditorMapping.items(review.steps))
        #expect(model.baysylCurrentSteps == review.steps)
        #expect(BaysylLoadDecision.tookEffect(expected: review.steps, editor: model.baysylCurrentSteps))
        // What the stock editor does with a value it does not offer: its first option. The read-back sees it.
        let off = [TherapyStep(minutes: 0, value: Self.d("40.5"))]
        model.updateFromTherapyItems(TherapyEditorMapping.items(off))
        #expect(!BaysylLoadDecision.tookEffect(expected: off, editor: model.baysylCurrentSteps))
        #expect(!TherapyEditorMapping.fits(off, frame: probe.frame))
    }

    @Test("Carb ratio editor: loaded items become exactly the reviewed steps") func crModelRoundTrip() throws {
        let model = CarbRatioEditor.StateModel()
        let probe = model.baysylProbe(fresh: false)
        let wanted = [Self.step("00:00", "10"), Self.step("04:30", "12.5"), Self.step("19:00", "9")]
        let review = try BaysylRestoreCheck.evaluate(wanted, kind: .cr, stored: [Self.step("00:00", "10")], frame: probe.frame)
            .get()
        model.updateFromTherapyItems(TherapyEditorMapping.items(review.steps))
        #expect(model.baysylCurrentSteps == review.steps)
        #expect(model.baysylSavedSteps.isEmpty)
    }

    // MARK: - History (pure)

    static func version(_ kind: TherapyKind, _ seconds: TimeInterval, steps: [TherapyStep] = basal) -> BaysylSettingsVersion {
        BaysylSettingsVersion(id: UUID(), savedAt: Date(timeIntervalSince1970: seconds), kind: kind, steps: steps, source: .typed)
    }

    @Test("History keeps 50 per type, newest first, and drops impossible versions") func historyBounds() {
        var all = (0 ..< 70).map { Self.version(.basal, Double($0)) }
        all += (0 ..< 10).map { Self.version(.isf, Double($0)) }
        all.append(Self.version(.cr, 5, steps: []))
        all.append(Self.version(.cr, 6, steps: Array(repeating: Self.step("00:00", "5"), count: 49)))
        // The same id twice: kept once.
        let twin = Self.version(.isf, 500)
        all += [twin, twin]
        let trimmed = BaysylSettingsHistory.trimmed(all)
        #expect(trimmed.filter { $0.kind == .basal }.count == 50)
        #expect(trimmed.filter { $0.kind == .isf }.count == 11)
        #expect(trimmed.filter { $0.kind == .cr }.isEmpty)
        #expect(trimmed.first?.savedAt == Date(timeIntervalSince1970: 500))
        #expect(zip(trimmed, trimmed.dropFirst()).allSatisfy { $0.savedAt >= $1.savedAt })
        #expect(trimmed.filter { $0.kind == .basal }.last?.savedAt == Date(timeIntervalSince1970: 20))
        #expect(Set(trimmed.map(\.id)).count == trimmed.count)
    }

    @Test("History file: garbage, oversize or another schema reads as unusable; the bounds hold after reading") func historyDecode() throws {
        #expect(BaysylSettingsHistory.decode(nil) == BaysylSettingsLedgerFile())
        #expect(BaysylSettingsHistory.decode(Data("not json".utf8)) == BaysylSettingsLedgerFile())
        #expect(BaysylSettingsHistory.decodeChecked(Data("not json".utf8)) == nil)
        #expect(BaysylSettingsHistory.decode(Data(count: BaysylSettingsHistory.maxFileBytes + 1)) == BaysylSettingsLedgerFile())
        #expect(BaysylSettingsHistory.decodeChecked(Data(count: BaysylSettingsHistory.maxFileBytes + 1)) == nil)
        let big = BaysylSettingsLedgerFile(versions: (0 ..< 80).map { Self.version(.cr, Double($0)) })
        let decoded = BaysylSettingsHistory.decode(try JSONEncoder().encode(big))
        #expect(decoded.versions.count == 50)
        var later = big
        later.v = 2
        #expect(BaysylSettingsHistory.decodeChecked(try JSONEncoder().encode(later)) == nil)
    }

    @Test(
        "Valid JSON with corrupt schedules: nothing traps, and no such version reaches the History list"
    ) func historyCorruptSchedules() throws {
        // The arithmetic the list runs for every row, on the raw corrupt values (as if they had got through).
        let lowest = [TherapyStep(minutes: Int.min, value: 1)]
        let highThenLow = [TherapyStep(minutes: Int.max, value: 1), TherapyStep(minutes: Int.min, value: 1)]
        #expect(TherapySchedule.dailyTotal(lowest) == 24)
        #expect(TherapySchedule.dailyTotal(highThenLow) == 24)
        #expect(TherapySchedule.dailyTotal([TherapyStep(minutes: 0, value: Decimal.nan)]) == 0)
        #expect(TherapySchedule.dailyTotal(Self.basal) == 16)
        for steps in [lowest, highThenLow] {
            let raw = Self.version(.basal, 10, steps: steps)
            #expect(!BaysylSettingsHistory.summaryLine(raw, units: .mgdL).isEmpty)
            #expect(!TherapySchedule.isWellFormed(steps))
            #expect(
                Self
                    .reason(BaysylRestoreCheck.evaluate(steps, kind: .basal, stored: Self.basal, frame: Self.basalFrame())) != nil
            )
            #expect(TherapySchedule.value(at: 0, in: steps) != Self.d("-1"))
            #expect(!TherapySchedule.clock(steps[0].minutes).isEmpty)
        }
        // A percent that would not fit an Int does not trap.
        #expect(TherapyCheck.percent(old: Self.d("0.0000000000000000001"), new: 9000) == 1_000_000)

        // The file: structurally valid JSON, 1 to 48 steps each, but times and values no editor could have saved.
        let good = Self.version(.basal, 50)
        let bad: [[TherapyStep]] = [
            lowest,
            highThenLow,
            [TherapyStep(minutes: 30, value: 1)],
            [TherapyStep(minutes: 0, value: 1), TherapyStep(minutes: 45, value: 1)],
            [TherapyStep(minutes: 0, value: 1), TherapyStep(minutes: 0, value: 2)],
            [TherapyStep(minutes: 0, value: 1), TherapyStep(minutes: 600, value: 1), TherapyStep(minutes: 300, value: 1)],
            [TherapyStep(minutes: 0, value: 1), TherapyStep(minutes: 1440, value: 1)],
            [TherapyStep(minutes: 0, value: 0)],
            [TherapyStep(minutes: 0, value: -1)],
            [TherapyStep(minutes: 0, value: 20000)]
        ]
        var versions = [good]
        for (index, steps) in bad.enumerated() {
            versions.append(Self.version(.basal, Double(100 + index), steps: steps))
        }
        let oversizedEvent = BaysylSettingsEvent(
            at: Date(timeIntervalSince1970: 5), action: .save, kind: .basal, source: "typed",
            old: Array(repeating: TherapyStep(minutes: Int.min, value: 1), count: 60), new: []
        )
        let file = BaysylSettingsLedgerFile(versions: versions, events: [oversizedEvent])
        let decoded = try #require(BaysylSettingsHistory.decodeChecked(try JSONEncoder().encode(file)))
        #expect(decoded.versions.map(\.id) == [good.id])
        #expect(decoded.events.isEmpty)
        for version in decoded.versions {
            #expect(!BaysylSettingsHistory.summaryLine(version, units: .mgdL).isEmpty)
        }
    }

    @Test("The first save also keeps the schedule from before; events are capped") func recordingSave() {
        let event = BaysylSettingsEvent(at: Date(), action: .save, kind: .isf, source: "typed", old: [], new: [])
        let old = [Self.step("00:00", "40")]
        let new = [Self.step("00:00", "44")]
        let first = BaysylSettingsHistory.recordingSave(
            BaysylSettingsLedgerFile(), version: Self.version(.isf, 100, steps: new), old: old, event: event
        )
        #expect(first.versions.map(\.source) == [.typed, .before])
        #expect(first.versions.last?.steps == old)
        let second = BaysylSettingsHistory.recordingSave(
            first,
            version: Self.version(.isf, 200, steps: old),
            old: new,
            event: event
        )
        #expect(second.versions.count == 3)
        // An unknown (empty) or malformed "before" is not kept as a version.
        let unknown = BaysylSettingsHistory.recordingSave(
            BaysylSettingsLedgerFile(), version: Self.version(.isf, 100, steps: new), old: [], event: event
        )
        #expect(unknown.versions.map(\.source) == [.typed])
        let malformed = BaysylSettingsHistory.recordingSave(
            BaysylSettingsLedgerFile(),
            version: Self.version(.isf, 100, steps: new),
            old: [TherapyStep(minutes: Int.min, value: 1)],
            event: event
        )
        #expect(malformed.versions.map(\.source) == [.typed])
        var file = BaysylSettingsLedgerFile()
        for index in 0 ..< 130 {
            file = BaysylSettingsHistory.recordingEvent(file, BaysylSettingsEvent(
                at: Date(timeIntervalSince1970: Double(index)), action: .save, kind: .cr, source: "typed", old: [], new: []
            ))
        }
        #expect(file.events.count == BaysylSettingsHistory.eventLimit)
        #expect(file.events.first?.at == Date(timeIntervalSince1970: 129))
        let summary = BaysylSettingsHistory.summary(second)
        #expect(summary.counts == ["isf": 3])
        #expect(summary.newest["isf"] == Date(timeIntervalSince1970: 200))
    }

    @Test("Where saved values came from") func saveSource() {
        let load = BaysylPendingLoad(kind: .basal, steps: Self.basal, source: .suggestion, sourceID: "basal-1")
        let same = BaysylSettingsHistory.source(kind: .basal, new: Self.basal, pending: load)
        #expect(same.source == .suggestion && same.id == "basal-1" && !same.edited)
        let edited = BaysylSettingsHistory.source(kind: .basal, new: [Self.step("00:00", "0.5")], pending: load)
        #expect(edited.source == .suggestion && edited.edited)
        #expect(BaysylSettingsHistory.source(kind: .isf, new: Self.basal, pending: load).source == .typed)
        #expect(BaysylSettingsHistory.source(kind: .basal, new: Self.basal, pending: nil).source == .typed)
    }

    @Test("Notes for a suggestion or a restore; none for a typed save") func notes() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let when = ISO8601DateFormatter().date(from: "2031-03-01T05:14:00Z")!
        #expect(
            BaysylSettingsHistory
                .noteText(kind: .basal, source: .suggestion, id: "basal-x1", restoredFrom: nil, edited: false)
                == "Settings: basal from Baysyl suggestion basal-x1"
        )
        #expect(
            BaysylSettingsHistory
                .noteText(kind: .isf, source: .restore, id: nil, restoredFrom: when, edited: true, timeZone: zone)
                == "Settings: ISF restored from Feb 28 2031 9:14 pm, edited before Save"
        )
        #expect(BaysylSettingsHistory.noteText(kind: .cr, source: .typed, id: nil, restoredFrom: nil, edited: false) == nil)
        #expect(BaysylNoteOutbox.isKept("Settings: basal from Baysyl suggestion x"))
    }

    // MARK: - Ledger with a temporary file

    final class NoteSink: @unchecked Sendable {
        var notes: [String] = []
    }

    final class Flag: @unchecked Sendable {
        var on: Bool
        init(_ on: Bool) { self.on = on }
    }

    /// A ledger on its own temporary folder and its own UserDefaults suite.
    final class Rig {
        let name: String
        let defaults: UserDefaults
        let folder: URL
        let url: URL
        let sink: NoteSink
        let flag: Flag
        private(set) var ledger: BaysylSettingsLedger

        init(enabled: Bool = true, fileUnder blocker: Bool = false) throws {
            let name = "SettingsSuggestionsTests.\(UUID().uuidString)"
            guard let suite = UserDefaults(suiteName: name) else { throw CocoaError(.fileNoSuchFile) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            var url = folder.appendingPathComponent("settings-history.json")
            if blocker {
                // The history's own folder is a plain file: it can never be created, so every write fails.
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let plain = folder.appendingPathComponent("blocker")
                try Data("x".utf8).write(to: plain)
                url = plain.appendingPathComponent("settings-history.json")
            }
            let sink = NoteSink()
            let flag = Flag(enabled)
            self.name = name
            defaults = suite
            self.folder = folder
            self.url = url
            self.sink = sink
            self.flag = flag
            ledger = Rig.make(url: url, defaults: suite, flag: flag, sink: sink)
        }

        static func make(url: URL, defaults: UserDefaults, flag: Flag, sink: NoteSink) -> BaysylSettingsLedger {
            BaysylSettingsLedger(
                fileURL: url,
                defaults: defaults,
                isEnabled: { flag.on },
                sendNote: { sink.notes.append($0) }
            )
        }

        /// As after an app relaunch: a new ledger object on the same file and defaults, nothing in memory.
        func relaunch() {
            _ = ledger.fileForTesting()
            ledger = Rig.make(url: url, defaults: defaults, flag: flag, sink: sink)
        }

        /// One stock Save: the press, then the stock code's success.
        func save(_ kind: TherapyKind, old: [TherapyStep]?, new: [TherapyStep], at date: Date = Date()) {
            let ticket = ledger.saveStarted(kind: kind, old: old)
            ledger.didSave(ticket, new: new, at: date)
        }

        var file: BaysylSettingsLedgerFile { ledger.fileForTesting() }
        var applied: [BaysylAppliedSuggestion]? { BaysylAppliedLog.read(defaults) }

        func cleanUp() {
            _ = ledger.fileForTesting()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func load(_ id: String, _ steps: [TherapyStep] = basalPlus, kind: TherapyKind = .basal) -> BaysylPendingLoad {
        BaysylPendingLoad(kind: kind, steps: steps, source: .suggestion, sourceID: id)
    }

    @Test("A save after a loaded suggestion: version, applied id, one Note") func ledgerSuggestionSave() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let new = Self.basalPlus
        #expect(rig.ledger.noteLoaded(Self.load("basal-x1"), editorBefore: Self.basal))
        rig.save(.basal, old: Self.basal, new: new)
        let file = rig.file
        #expect(file.versions.map(\.source) == [.suggestion, .before])
        #expect(file.versions.first?.sourceID == "basal-x1")
        #expect(file.versions.first?.edited == false)
        #expect(file.versions.last?.steps == Self.basal)
        #expect(file.events.map(\.action) == [.save, .loadSuggestion])
        #expect(file.events.first?.old == Self.basal && file.events.first?.new == new)
        #expect(rig.sink.notes == ["Settings: basal from Baysyl suggestion basal-x1"])
        #expect(rig.defaults.string(forKey: BaysylSettingsLedger.lastAppliedIDKey) == "basal-x1")
        #expect(rig.applied?.map(\.id) == ["basal-x1"])
        #expect(rig.applied?.first?.kind == .basal)
        #expect((rig.defaults.dictionary(forKey: BaysylSettingsLedger.countsKey) as? [String: Int]) == ["basal": 2])
        #expect(rig.defaults.object(forKey: BaysylSettingsLedger.writeFailedAtKey) == nil)

        // The next save is typed: no Note, no new applied id.
        rig.save(.basal, old: new, new: Self.basal)
        #expect(rig.file.versions.first?.source == .typed)
        #expect(rig.sink.notes.count == 1)
        #expect(rig.applied?.count == 1)
    }

    @Test(
        "Applied ids survive a relaunch and other saves: A, then B, then a typed save, then a restore"
    ) func ledgerAppliedPersists() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let one = [Self.step("00:00", "40")]
        let two = [Self.step("00:00", "44")]
        rig.ledger.noteLoaded(Self.load("basal-a"), editorBefore: Self.basal)
        rig.save(.basal, old: Self.basal, new: Self.basalPlus)
        rig.relaunch()
        rig.ledger.noteLoaded(Self.load("isf-b", two, kind: .isf), editorBefore: one)
        rig.save(.isf, old: one, new: two)
        rig.save(.isf, old: two, new: one)
        rig.ledger.noteLoaded(
            BaysylPendingLoad(kind: .basal, steps: Self.basal, source: .restore, restoredFrom: Self.now),
            editorBefore: Self.basalPlus
        )
        rig.save(.basal, old: Self.basalPlus, new: Self.basal)
        rig.relaunch()
        #expect(rig.applied?.map(\.id) == ["basal-a", "isf-b"])
        // The snapshot's "last applied" moved on to B; A is still refused.
        #expect(rig.defaults.string(forKey: BaysylSettingsLedger.lastAppliedIDKey) == "isf-b")
        let again = Self.suggestion("basal-a")
        let far = Self.now.addingTimeInterval(30 * Self.day)
        var fresh = again
        fresh.createdAt = far.addingTimeInterval(-Self.hour)
        let context = Self.context([fresh], applied: rig.applied, now: far)
        #expect(Self.outcome(fresh, context)?.contains("already") == true)
        #expect(rig.file.versions.first?.source == .restore)
        #expect(rig.sink.notes.count == 3)

        // A stored record that is not ours reads as unreadable, and is not overwritten by the next save.
        rig.defaults.set("not data", forKey: BaysylAppliedLog.key)
        #expect(rig.applied == nil)
        rig.ledger.noteLoaded(Self.load("basal-c"), editorBefore: Self.basal)
        rig.save(.basal, old: Self.basal, new: Self.basalPlus)
        #expect(rig.applied == nil)
    }

    @Test(
        "A Save keeps the source it was pressed with, whatever is loaded or closed while the pump answers"
    ) func ledgerSaveInFlight() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let a = Self.basalPlus
        let b = Self.basal.map { TherapyStep(minutes: $0.minutes, value: $0.value + Self.d("0.1")) }

        // Load A, press Save; while the pump is busy B is loaded; the pump then accepts A.
        rig.ledger.noteLoaded(Self.load("basal-a", a), editorBefore: Self.basal)
        let ticketA = rig.ledger.saveStarted(kind: .basal, old: Self.basal)
        rig.ledger.noteLoaded(Self.load("basal-b", b), editorBefore: a)
        rig.ledger.didSave(ticketA, new: a)
        #expect(rig.file.versions.first?.sourceID == "basal-a")
        #expect(rig.file.versions.first?.edited == false)
        #expect(rig.applied?.map(\.id) == ["basal-a"])
        #expect(rig.sink.notes == ["Settings: basal from Baysyl suggestion basal-a"])
        // B was never saved: it is still what the editor holds, and a later Save of it is B's.
        rig.save(.basal, old: a, new: b)
        #expect(rig.file.versions.first?.sourceID == "basal-b")
        #expect(rig.applied?.map(\.id) == ["basal-a", "basal-b"])

        // Load, press Save, leave the editor (a new editor opens) before the pump answers.
        let c = Self.basal
        rig.ledger.noteLoaded(
            BaysylPendingLoad(kind: .basal, steps: c, source: .restore, restoredFrom: Self.now), editorBefore: b
        )
        let ticketC = rig.ledger.saveStarted(kind: .basal, old: b)
        rig.ledger.editorOpened(.basal)
        rig.ledger.didSave(ticketC, new: c)
        #expect(rig.file.versions.first?.source == .restore)
        #expect(rig.sink.notes.count == 3)

        // A Save that was typed stays typed even if something is loaded before the pump answers.
        let typedTicket = rig.ledger.saveStarted(kind: .basal, old: c)
        rig.ledger.noteLoaded(Self.load("basal-d", a), editorBefore: c)
        rig.ledger.didSave(typedTicket, new: b)
        #expect(rig.file.versions.first?.source == .typed)
        #expect(rig.applied?.map(\.id) == ["basal-a", "basal-b"])
        #expect(rig.sink.notes.count == 3)
    }

    @Test("A failed Save records nothing, and the retry still knows its source") func ledgerFailedSave() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        rig.ledger.noteLoaded(Self.load("basal-a"), editorBefore: Self.basal)
        // The pump refuses: the stock code never calls didSave, the ticket is dropped.
        _ = rig.ledger.saveStarted(kind: .basal, old: Self.basal)
        #expect(rig.file.versions.isEmpty)
        #expect(rig.file.events.map(\.action) == [.loadSuggestion])
        #expect(rig.sink.notes.isEmpty)
        #expect(rig.applied == [])
        #expect(rig.defaults.string(forKey: BaysylSettingsLedger.lastAppliedIDKey) == nil)
        // He presses Save again and the pump accepts.
        rig.save(.basal, old: Self.basal, new: Self.basalPlus)
        #expect(rig.file.versions.first?.sourceID == "basal-a")
        #expect(rig.applied?.map(\.id) == ["basal-a"])
    }

    @Test(
        "A new editor forgets an old load; coming back to the same editor does not; a withdrawn load is forgotten"
    ) func ledgerEditorLifecycle() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        let old = [Self.step("00:00", "10")]
        let new = [Self.step("00:00", "11")]
        let restore = BaysylPendingLoad(kind: .cr, steps: new, source: .restore, restoredFrom: Self.now)
        // Loaded, editor left without saving, a new editor opened, values typed and saved.
        rig.ledger.noteLoaded(restore, editorBefore: old)
        rig.ledger.editorOpened(.cr)
        rig.save(.cr, old: old, new: new)
        #expect(rig.file.versions.first?.source == .typed)
        #expect(rig.sink.notes.isEmpty)
        // Loaded, a look at another tab and back (nothing tells the ledger), then Save: the source is kept.
        rig.ledger.noteLoaded(restore, editorBefore: new)
        rig.save(.cr, old: new, new: new)
        #expect(rig.file.versions.first?.source == .restore)
        #expect(rig.sink.notes.count == 1)
        // The editor did not take a load and was put back: the next Save is typed.
        let other = BaysylPendingLoad(kind: .cr, steps: old, source: .suggestion, sourceID: "cr-a")
        rig.ledger.noteLoaded(other, editorBefore: new)
        rig.ledger.loadWithdrawn(other)
        rig.save(.cr, old: new, new: old)
        #expect(rig.file.versions.first?.source == .typed)
        #expect(rig.applied == [])
        // Another kind's load is not touched by this kind's editor opening.
        rig.ledger.noteLoaded(Self.load("basal-a"), editorBefore: Self.basal)
        rig.ledger.editorOpened(.cr)
        rig.save(.basal, old: Self.basal, new: Self.basalPlus)
        #expect(rig.file.versions.first?.sourceID == "basal-a")
    }

    @Test("Switch off or safe mode: no load is accepted, and nothing at all is recorded") func ledgerOff() throws {
        let rig = try Rig(enabled: false)
        defer { rig.cleanUp() }
        let accepted = rig.ledger.noteLoaded(Self.load("cr-1", [Self.step("00:00", "11")], kind: .cr), editorBefore: [])
        #expect(!accepted)
        rig.save(.cr, old: [Self.step("00:00", "10")], new: [Self.step("00:00", "11")])
        let file = rig.file
        #expect(file.versions.isEmpty)
        #expect(file.events.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.url.path))
        #expect(rig.sink.notes.isEmpty)
        #expect(rig.applied == [])
        #expect(rig.defaults.string(forKey: BaysylSettingsLedger.lastAppliedIDKey) == nil)
        #expect(rig.defaults.object(forKey: BaysylSettingsLedger.countsKey) == nil)

        // Switched off between the load and the Save: the Save records nothing, and the load is used up.
        rig.flag.on = true
        #expect(rig.ledger.noteLoaded(Self.load("cr-2", [Self.step("00:00", "11")], kind: .cr), editorBefore: []))
        rig.flag.on = false
        rig.save(.cr, old: [Self.step("00:00", "10")], new: [Self.step("00:00", "11")])
        #expect(rig.file.versions.isEmpty)
        #expect(rig.applied == [])
        rig.flag.on = true
        rig.save(.cr, old: [Self.step("00:00", "11")], new: [Self.step("00:00", "12")])
        #expect(rig.file.versions.first?.source == .typed)
    }

    @Test("Sixty saves keep fifty versions") func ledgerBounded() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        for index in 0 ..< 60 {
            rig.save(
                .isf,
                old: [TherapyStep(minutes: 0, value: Decimal(40 + index))],
                new: [TherapyStep(minutes: 0, value: Decimal(41 + index))],
                at: Date(timeIntervalSince1970: Double(1000 + index))
            )
        }
        let file = rig.file
        #expect(file.versions.count == 50)
        #expect(file.versions.first?.steps.first?.value == 100)
    }

    @Test("A history write that fails does not claim a version in the snapshot, and says so") func ledgerWriteFails() throws {
        let rig = try Rig(fileUnder: true)
        defer { rig.cleanUp() }
        rig.ledger.noteLoaded(Self.load("basal-a"), editorBefore: Self.basal)
        rig.save(.basal, old: Self.basal, new: Self.basalPlus)
        #expect(rig.file.versions.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.url.path))
        #expect(rig.defaults.object(forKey: BaysylSettingsLedger.countsKey) == nil)
        #expect(rig.defaults.object(forKey: BaysylSettingsLedger.newestKey) == nil)
        #expect(rig.defaults.object(forKey: BaysylSettingsLedger.writeFailedAtKey) is Date)
        // The therapy Save itself happened: the applied id and the Note are still true and still recorded.
        #expect(rig.applied?.map(\.id) == ["basal-a"])
        #expect(rig.sink.notes.count == 1)
    }

    @Test(
        "An unreadable history file is moved aside, not written over; a later good write clears the warning"
    ) func ledgerUnreadableFile() throws {
        let rig = try Rig()
        defer { rig.cleanUp() }
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        let garbage = Data("{\"v\": 7, \"versions\": \"from a later build\"}".utf8)
        try garbage.write(to: rig.url)
        rig.defaults.set(Date(timeIntervalSince1970: 1), forKey: BaysylSettingsLedger.writeFailedAtKey)
        rig.save(.cr, old: [Self.step("00:00", "10")], new: [Self.step("00:00", "11")])
        #expect(rig.file.versions.count == 2)
        let aside = rig.folder.appendingPathComponent("settings-history.unreadable.json")
        #expect((try? Data(contentsOf: aside)) == garbage)
        #expect(rig.defaults.object(forKey: BaysylSettingsLedger.writeFailedAtKey) == nil)
        #expect((rig.defaults.dictionary(forKey: BaysylSettingsLedger.countsKey) as? [String: Int]) == ["cr": 2])
    }

    // MARK: - Switch and snapshot

    @Test("The switch: on by default, off when switched off, off in safe mode; reported and fingerprinted") func switchAndSnapshot() throws {
        let name = "SettingsSuggestionsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BaysylAddOns.isOn(key: BaysylAddOns.settingsSuggestionsKey, defaults: defaults, safeMode: false))
        #expect(!BaysylAddOns.isOn(key: BaysylAddOns.settingsSuggestionsKey, defaults: defaults, safeMode: true))
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).settingsSuggestions == true)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: true).settingsSuggestions == false)
        defaults.set(false, forKey: BaysylAddOns.settingsSuggestionsKey)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).settingsSuggestions == false)
        #expect(BaysylAddOnState.reportedDefaults[BaysylAddOns.settingsSuggestionsKey] == true)

        let data = try JSONCoding.encoder.encode(BaysylAddOnState.current(defaults: defaults, safeMode: false))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["settingsSuggestions"] as? Bool == false)
    }

    @Test("History counts, suggestion ids and the applied id are state, outside the fingerprint") func stateKeys() throws {
        let name = "SettingsSuggestionsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let before = BaysylAddOnState.current(defaults: defaults, safeMode: false).withSettingsState(defaults: defaults)
        #expect(before.settingsHistoryCounts == nil && before.settingsSuggestionApplied == nil)

        let at = Date(timeIntervalSince1970: 1_796_000_000)
        defaults.set(["basal": 3, "isf": 1], forKey: BaysylSettingsLedger.countsKey)
        defaults.set(["basal": at], forKey: BaysylSettingsLedger.newestKey)
        defaults.set(["basal-x1"], forKey: BaysylBriefStore.suggestionIDsKey)
        defaults.set("basal-x1", forKey: BaysylSettingsLedger.lastAppliedIDKey)
        defaults.set(at, forKey: BaysylSettingsLedger.lastAppliedAtKey)
        let after = BaysylAddOnState.current(defaults: defaults, safeMode: false).withSettingsState(defaults: defaults)
        #expect(after.settingsHistoryCounts == ["basal": 3, "isf": 1])
        #expect(after.settingsHistoryNewest == ["basal": at])
        #expect(after.settingsSuggestionIds == ["basal-x1"])
        #expect(after.settingsSuggestionApplied == "basal-x1" && after.settingsSuggestionAppliedAt == at)
        #expect(after != before)
        #expect(after.fingerprintForm == before.fingerprintForm)

        let json = try #require(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(after)) as? [String: Any])
        for key in [
            "settingsHistoryCounts",
            "settingsHistoryNewest",
            "settingsSuggestionIds",
            "settingsSuggestionApplied",
            "settingsSuggestionAppliedAt"
        ]
        {
            #expect(json[key] != nil, "\(key) missing")
        }
        #expect(try JSONCoding.decoder.decode(BaysylAddOnState.self, from: JSONCoding.encoder.encode(after)) == after)
    }

    // MARK: - Static check: the new code cannot store a therapy setting

    static func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The code without `//` comments, so a comment that names a function is not counted as a call.
    static func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard let range = line.range(of: "//") else { return String(line) }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    }

    @Test("No new file calls anything that stores a therapy setting") func noPersistenceCalls() throws {
        let forbidden = [
            "saveProfile", "syncBasalRateSchedule", "storage.save", "saveAsync", "FileStorage", "OpenAPS.Settings",
            "uploadProfiles", "pumpManager", "deviceManager", "settingsManager.settings", ".save(", "save()",
            "broadcaster", "Nightscout", "URLSession", "TidepoolManager"
        ]
        for path in [
            "Trio/Sources/Modules/Baysyl/SettingsSuggestions.swift",
            "Trio/Sources/Modules/Baysyl/SettingsHistory.swift",
            "Trio/Sources/Modules/Baysyl/SettingsSuggestionViews.swift"
        ] {
            let text = try Self.code(Self.source(path))
            for word in forbidden {
                #expect(!text.contains(word), "\(path) contains \(word)")
            }
        }
    }

    static let rootViews = [
        "Trio/Sources/Modules/BasalProfileEditor/View/BasalProfileEditorRootView.swift",
        "Trio/Sources/Modules/ISFEditor/View/ISFEditorRootView.swift",
        "Trio/Sources/Modules/CarbRatioEditor/View/CarbRatioEditorRootView.swift"
    ]
    static let stateModels = [
        "Trio/Sources/Modules/BasalProfileEditor/BasalProfileEditorStateModel.swift",
        "Trio/Sources/Modules/ISFEditor/ISFEditorStateModel.swift",
        "Trio/Sources/Modules/CarbRatioEditor/CarbRatioEditorStateModel.swift"
    ]

    static func count(_ word: String, in text: String) -> Int {
        text.components(separatedBy: word).count - 1
    }

    @Test("Each editor's load closure only assigns its in-memory therapyItems") func loadClosures() throws {
        for path in Self.rootViews {
            let lines = try Self.source(path).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            let loads = lines.filter { $0.hasPrefix("load:") }
            #expect(loads == ["load: { items in state.therapyItems = items }"], "\(path): \(loads)")
            #expect(lines.filter { $0.contains("BaysylScheduleTools(") }.count == 1, "\(path)")
        }
    }

    @Test("The stock files still hold exactly one Save call each, and the hooks sit around it, not in it") func stockSaveCalls() throws {
        // Source checks only: they show where the calls are written, not what runs. A second `state.save()`
        // (in an onChange or onDisappear, say) or a second `provider.saveProfile(` would be the real danger.
        for path in Self.rootViews {
            let text = try Self.code(Self.source(path))
            #expect(Self.count("state.save()", in: text) == 1, "\(path)")
            // The only ".save(" in the view is that same call.
            #expect(Self.count(".save(", in: text) == 1, "\(path)")
            #expect(Self.count("saveProfile", in: text) == 0, "\(path)")
            #expect(Self.count("BaysylSettingsLedger", in: text) == 0, "\(path)")
            #expect(Self.count("state.therapyItems = ", in: text) == 2, "\(path)")
        }
        for path in Self.stateModels {
            let text = try Self.code(Self.source(path))
            #expect(Self.count("provider.saveProfile(", in: text) == 1, "\(path)")
            #expect(Self.count("BaysylSettingsLedger.shared.saveStarted(", in: text) == 1, "\(path)")
            #expect(Self.count("BaysylSettingsLedger.shared.didSave(", in: text) == 1, "\(path)")
            #expect(Self.count("BaysylSettingsLedger", in: text) == 2, "\(path)")
            #expect(Self.count("func save()", in: text) == 1, "\(path)")
            // The one function the feature added to each state model only reads storage.
            let start = try #require(text.range(of: "func baysylRefreshStored()"))
            let rest = text[start.upperBound...]
            let end = rest.range(of: "\n        func ")?.lowerBound ?? rest.endIndex
            let body = String(rest[..<end])
            #expect(body.contains("retrieve("), "\(path)")
            for word in ["save", "Save", "sync", "upload", "remove", "append", "pump", "nightscout"] {
                #expect(!body.contains(word), "\(path): baysylRefreshStored mentions \(word)")
            }
        }
    }

    @Test("History is recorded only after the stock save stored the schedule; the ticket is taken before it") func recordAfterSave() throws {
        // Text order only. That a failed basal Save records nothing is shown with the ledger (ledgerFailedSave);
        // that the stock code reaches these lines in this order at run time needs the simulator.
        for path in [Self.stateModels[1], Self.stateModels[2]] {
            let text = try Self.code(Self.source(path))
            let ticket = try #require(text.range(of: "BaysylSettingsLedger.shared.saveStarted("))
            let save = try #require(text.range(of: "provider.saveProfile(profile)"))
            let record = try #require(text.range(of: "BaysylSettingsLedger.shared.didSave("))
            #expect(ticket.lowerBound < save.lowerBound && save.lowerBound < record.lowerBound, "\(path)")
        }
        let basal = try Self.code(Self.source(Self.stateModels[0]))
        let ticket = try #require(basal.range(of: "BaysylSettingsLedger.shared.saveStarted("))
        let save = try #require(basal.range(of: "provider.saveProfile(profile)"))
        let finished = try #require(basal.range(of: "case .finished:"))
        let failure = try #require(basal.range(of: "case .failure:"))
        let record = try #require(basal.range(of: "BaysylSettingsLedger.shared.didSave("))
        #expect(ticket.lowerBound < save.lowerBound && save.lowerBound < finished.lowerBound)
        #expect(finished.lowerBound < record.lowerBound && record.lowerBound < failure.lowerBound)
    }

    @Test("The ledger writes no log line on its caller's thread") func logOnlyOnTheQueue() throws {
        // Trio's debug() runs its sink synchronously under a global lock. In the functions the editors call,
        // every debug( must come after the queue.async that carries it. Text order within each function.
        let text = try Self.code(Self.source("Trio/Sources/Modules/Baysyl/SettingsHistory.swift"))
        for name in ["func noteLoaded(", "func loadWithdrawn(", "func saveStarted(", "func didSave(", "func editorOpened("] {
            let start = try #require(text.range(of: name), "\(name) missing")
            let rest = text[start.upperBound...]
            let end = rest.range(of: "\n    func ")?.lowerBound ?? rest.range(of: "\n    /// ")?.lowerBound ?? rest.endIndex
            let body = String(rest[..<end])
            guard let log = body.range(of: "debug(") else { continue }
            let hop = try #require(body.range(of: "queue.async"), "\(name) logs without the queue")
            #expect(hop.lowerBound < log.lowerBound, "\(name) logs before queue.async")
        }
    }
}
