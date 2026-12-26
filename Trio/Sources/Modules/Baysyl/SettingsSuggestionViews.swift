import SwiftUI

// The History and Baysyl suggestion buttons at the top of the basal, ISF and carb ratio editors, and the screens
// behind them.
//
// What these views can do to an editor: call its `load` closure with a list of `TherapySettingItem`s, after the
// user has seen the old-against-new review and tapped "Load into editor". Each editor's `load` closure only
// assigns its in-memory `therapyItems` (the field the wheel writes when values are typed). Nothing here stores a
// therapy setting; the editor's Save button, pressed by the user, is the only way a schedule is stored.
//
// Main thread: no lock is taken and no file is read from a view body. The brief, the switch and the applied
// record are read in a detached task; the history file is read on the ledger's own queue. At "Load into
// editor" (a tap, not a view body) the editor reads its own stored schedule again, as it does when it opens.

/// The buttons, shown above a schedule editor. Shows nothing while "Settings suggestions" is off or in safe mode.
struct BaysylScheduleTools: View {
    let kind: TherapyKind
    /// The saved schedule as the editor shows it (its `initialItems`). Passed as a value so this view is drawn
    /// again, and its checks run again, when a Save changes it.
    let saved: [TherapyStep]
    /// What the editor holds now (its `items`), to say when loading would replace unsaved edits.
    let current: [TherapyStep]
    /// A Save is in flight (basal: waiting for the pump). The buttons are disabled and nothing loads.
    let busy: Bool
    /// The editor as it is at the moment of the call: grid, options, display unit, the stored schedule, what
    /// it holds, whether a Save is in flight. `true` asks the editor to read storage again first (used at
    /// "Load into editor"); `false` uses what it read when it opened or last saved.
    let editor: (Bool) -> BaysylEditorProbe
    /// Puts the items into the editor's in-memory `therapyItems`. Nothing else.
    let load: ([TherapySettingItem]) -> Void

    @State private var enabled = false
    @State private var inbox = BaysylSuggestionInbox.empty
    @State private var rejected = false
    @State private var presented: Presented?
    @State private var staged: BaysylStagedLoad?
    @State private var loadedLine: String?
    @State private var didAutoOpen = false
    @State private var opened = false
    @State private var refreshRound = 0
    /// Baysyl's text takes for this schedule's blocks (build 32). Display only.
    @State private var blockTakes: [BaysylSettingTake] = []

    struct Presented: Identifiable {
        enum Content {
            case suggestion(BaysylSettingsSuggestion, Result<TherapyReview, TherapyCheckFailure>)
            case history
            case takes
        }

        let id = UUID()
        let content: Content
    }

    static let historyTitle = "History"
    static let suggestionTitle = "Baysyl suggestion"
    static let rejectedSuffix = " (rejected)"
    static let busyLine = "Saving. History and suggestions are back when the Save has finished."
    /// How long after a load the editor is read back. The stock editor turns loaded values into its own items
    /// in its next view update; this is far longer than that takes.
    static let readBackDelay: UInt64 = 300_000_000

    private var mySuggestion: BaysylSettingsSuggestion? {
        BaysylSettingsSuggestionCheck.pick(kind, from: inbox.suggestions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Always there, so the modifiers below have a view to live on while the buttons are hidden.
            // (On a container with nothing in it they would never run, and the buttons could never appear.)
            Color.clear.frame(height: 0)
            if enabled {
                buttons
            }
        }
        .onAppear {
            // The first appearance of this view is a new editor: forget what an earlier editor had loaded.
            // Coming back to the same editor (another tab and back) keeps it, with the values still loaded.
            if !opened {
                opened = true
                BaysylSettingsLedger.shared.editorOpened(kind)
            }
        }
        .task { await refresh() }
        .onReceive(
            Foundation.NotificationCenter.default.publisher(for: BaysylBriefStore.didChange).receive(on: DispatchQueue.main)
        ) { _ in
            Task { await refresh() }
        }
        .onChange(of: saved) { _, _ in
            // A Save happened (or the editor reloaded): the loaded line is no longer news.
            loadedLine = nil
            Task { await refresh() }
        }
        .onChange(of: busy) { _, _ in
            Task { await refresh() }
        }
        .sheet(item: $presented, onDismiss: applyStaged) { shown in
            NavigationStack {
                sheetContent(shown)
            }
        }
    }

    /// The takes for this schedule, with any block the saved schedule already matches turned into "keep".
    private var shownTakes: [BaysylSettingTake] {
        BaysylSettingTakes.settled(blockTakes, saved: saved.map { (minutes: $0.minutes, value: $0.value) })
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    presented = Presented(content: .history)
                } label: {
                    Label {
                        Text(verbatim: Self.historyTitle)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(busy)

                if mySuggestion != nil {
                    Button {
                        openSuggestion()
                    } label: {
                        Label {
                            Text(verbatim: Self.suggestionTitle + (rejected ? Self.rejectedSuffix : ""))
                        } icon: {
                            Image(systemName: rejected ? "xmark.octagon" : "sparkles")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(rejected ? Color.gray : Color.accentColor)
                    .disabled(busy)
                }
                if !shownTakes.isEmpty {
                    Button {
                        presented = Presented(content: .takes)
                    } label: {
                        Label {
                            Text(verbatim: BaysylScheduleTakesList.buttonTitle(shownTakes))
                        } icon: {
                            Image(systemName: "lightbulb")
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(shownTakes.contains { $0.verdict == .test } ? Color.orange : Color.accentColor)
                }
                Spacer(minLength: 0)
            }
            if busy {
                Text(verbatim: Self.busyLine)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            } else if let loadedLine {
                Text(verbatim: loadedLine)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func sheetContent(_ shown: Presented) -> some View {
        switch shown.content {
        case .takes:
            BaysylScheduleTakesList(takes: shownTakes)
        case let .suggestion(suggestion, outcome):
            BaysylTherapyReviewScreen(
                title: Self.suggestionTitle,
                details: Self.details(suggestion),
                units: editor(false).frame.units,
                outcome: outcome,
                replacesUnsaved: current != saved,
                onLoad: { review in
                    staged = BaysylStagedLoad(
                        load: BaysylPendingLoad(
                            kind: kind,
                            steps: review.steps,
                            source: .suggestion,
                            sourceID: suggestion.id
                        ),
                        candidate: suggestion.steps,
                        review: review,
                        suggestion: suggestion
                    )
                    presented = nil
                }
            )
        case .history:
            BaysylSettingsHistoryList(
                kind: kind,
                replacesUnsaved: current != saved,
                probe: { editor(false) },
                onLoad: { version, review in
                    staged = BaysylStagedLoad(
                        load: BaysylPendingLoad(
                            kind: kind,
                            steps: review.steps,
                            source: .restore,
                            restoredFrom: version.savedAt
                        ),
                        candidate: version.steps,
                        review: review,
                        suggestion: nil
                    )
                    presented = nil
                }
            )
        }
    }

    static func details(_ suggestion: BaysylSettingsSuggestion) -> [String] {
        var lines: [String] = []
        if !suggestion.reason.isEmpty { lines.append(suggestion.reason) }
        var made = "Suggestion " + (suggestion.id.isEmpty ? "without an id" : suggestion.id)
        if let createdAt = suggestion.createdAt {
            made += ", made " + BaysylSettingsHistory.noteDate(createdAt)
        }
        lines.append(made + ".")
        return lines
    }

    private func evaluate(_ suggestion: BaysylSettingsSuggestion) -> Result<TherapyReview, TherapyCheckFailure> {
        let probe: BaysylEditorProbe = editor(false)
        let context = BaysylSuggestionContext(
            all: inbox.suggestions,
            applied: inbox.applied,
            stored: probe.stored,
            shownSaved: probe.shownSaved,
            frame: probe.frame,
            now: Date()
        )
        return BaysylSettingsSuggestionCheck.evaluate(suggestion, context: context)
    }

    private func openSuggestion() {
        guard !busy, let suggestion = mySuggestion else { return }
        presented = Presented(content: .suggestion(suggestion, evaluate(suggestion)))
    }

    private func updateRejected() {
        guard let suggestion = mySuggestion else {
            rejected = false
            return
        }
        if case .failure = evaluate(suggestion) { rejected = true } else { rejected = false }
    }

    /// Runs when a sheet has gone. If "Load into editor" was tapped, everything is read again (the switch, the
    /// brief, the applied record, storage, the editor) and every rule is run again; only when the result is
    /// exactly the review that was shown are the values handed to `load`.
    private func applyStaged() {
        guard let waiting = staged else { return }
        staged = nil
        Task { await finishLoad(waiting) }
    }

    private func finishLoad(_ waiting: BaysylStagedLoad) async {
        var fresh: BaysylSuggestionInbox = await Self.readInbox()
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot samples exist only in this view's state; keep them for the simulator's load.
            if fresh.enabled, BaysylDebug.settingsSample != nil { fresh = inbox }
        #endif
        // From here to `load` nothing suspends: the editor is judged and filled in one main-thread turn.
        let probe: BaysylEditorProbe = editor(true)
        let decision = BaysylLoadDecision.decide(waiting, inbox: fresh, probe: probe, now: Date())
        guard case let .success(review) = decision else {
            if case let .failure(failure) = decision {
                loadedLine = "Not loaded: " + failure.reason
            }
            await refresh()
            return
        }
        guard BaysylSettingsLedger.shared.noteLoaded(waiting.load, editorBefore: probe.current) else {
            loadedLine = "Not loaded: Settings suggestions is off, or the app is in safe mode."
            return
        }
        load(TherapyEditorMapping.items(review.steps))
        switch waiting.load.source {
        case .suggestion:
            let name: String = waiting.load.sourceID ?? ""
            loadedLine = "Loaded Baysyl suggestion \(name) into the editor. Nothing is saved until you press Save."
        default:
            let when = waiting.load.restoredFrom.map { BaysylSettingsHistory.noteDate($0) } ?? "an earlier version"
            loadedLine = "Loaded the version from \(when) into the editor. Nothing is saved until you press Save."
        }
        await readBack(waiting.load, expected: review.steps, before: probe.current)
    }

    /// A moment after a load, reads the editor back. If it does not hold exactly the reviewed values (the stock
    /// editor falls back to its first option for a value or time it cannot find), the editor is put back as
    /// it was before the load, by the same in-memory assignment, and the line says so.
    private func readBack(_ loaded: BaysylPendingLoad, expected: [TherapyStep], before: [TherapyStep]) async {
        try? await Task.sleep(nanoseconds: Self.readBackDelay)
        let holds: [TherapyStep] = editor(false).current
        guard !BaysylLoadDecision.tookEffect(expected: expected, editor: holds) else { return }
        BaysylSettingsLedger.shared.loadWithdrawn(loaded)
        load(TherapyEditorMapping.items(before))
        loadedLine = "Not loaded: the editor did not take the reviewed values exactly, so it was put back as it was."
    }

    /// The switch, the brief's suggestions and the applied record, read off the main thread.
    static func readInbox() async -> BaysylSuggestionInbox {
        await Task.detached(priority: .utility) { () -> BaysylSuggestionInbox in
            let on: Bool = BaysylAddOns.settingsSuggestions
            let list: [BaysylSettingsSuggestion] = on ? (BaysylBriefStore.shared.displayBrief?.suggestions ?? []) : []
            let applied: [BaysylAppliedSuggestion]? = BaysylAppliedLog.read(UserDefaults.standard)
            return BaysylSuggestionInbox(enabled: on, suggestions: list, applied: applied)
        }.value
    }

    private func refresh() async {
        // Two refreshes can overlap (appearing, a new brief, a Save); only the newest one's answer is used.
        refreshRound += 1
        let round: Int = refreshRound
        var read: BaysylSuggestionInbox = await Self.readInbox()
        guard round == refreshRound else { return }
        #if DEBUG && targetEnvironment(simulator)
            if read.enabled {
                let probe: BaysylEditorProbe = editor(false)
                let base: [TherapyStep] = probe.stored ?? []
                if var sample = BaysylDebug.sampleSettingsSuggestion(kind: kind, baseline: base, frame: probe.frame) {
                    sample.basis = base
                    read.suggestions = [sample]
                    read.applied = []
                }
            }
        #endif
        enabled = read.enabled
        inbox = read
        let wanted: TherapyKind = kind
        blockTakes = read.enabled
            ? await Task.detached(priority: .utility) {
                BaysylSettingTakes.blocks(for: wanted.rawValue, in: BaysylBriefStore.shared.displayBrief?.takes)
            }.value
            : []
        updateRejected()
        #if DEBUG && targetEnvironment(simulator)
            if enabled, !didAutoOpen, let open = BaysylDebug.settingsOpen {
                didAutoOpen = true
                if open == "history" {
                    presented = Presented(content: .history)
                } else if open == "takes" {
                    presented = Presented(content: .takes)
                } else {
                    openSuggestion()
                }
            }
        #endif
    }
}

// MARK: - Review

/// Old against new for one schedule, or the reason it was rejected. "Load into editor" only appears for a
/// schedule that passed every check.
struct BaysylTherapyReviewScreen: View {
    let title: String
    let details: [String]
    let units: GlucoseUnits
    let outcome: Result<TherapyReview, TherapyCheckFailure>
    let replacesUnsaved: Bool
    let onLoad: (TherapyReview) -> Void

    static let loadTitle = "Load into editor"
    static let loadFootnote =
        "Load into editor only fills the editor. Nothing changes until you press Save there; leave the editor without "
            + "saving and the values are dropped."
    static let unsavedLine = "The editor has changes that are not saved. Loading replaces them."
    static let rejectedTitle = "Rejected"
    static let rejectedTail = "It cannot be loaded."

    var body: some View {
        List {
            if !details.isEmpty {
                Section {
                    ForEach(Array(details.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                    }
                }
            }
            switch outcome {
            case let .failure(failure):
                Section {
                    Label {
                        Text(verbatim: Self.rejectedTitle).bold()
                    } icon: {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.red)
                    }
                    Text(verbatim: failure.reason)
                    Text(verbatim: Self.rejectedTail).foregroundStyle(Color.secondary)
                }
            case let .success(review):
                rowsSection(review)
                if let newTotal = review.newTotal {
                    Section {
                        totalRow(old: review.oldTotal, new: newTotal)
                    }
                }
                Section {
                    if replacesUnsaved {
                        Text(verbatim: Self.unsavedLine).foregroundStyle(Color.orange)
                    }
                    Button {
                        onLoad(review)
                    } label: {
                        Text(verbatim: Self.loadTitle).bold().frame(maxWidth: .infinity)
                    }
                } footer: {
                    Text(verbatim: Self.loadFootnote)
                }
            }
        }
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rowsSection(_ review: TherapyReview) -> some View {
        let unit = TherapyFormat.unit(review.kind, units: units)
        return Section {
            ForEach(review.rows, id: \.minutes) { row in
                BaysylReviewRow(row: row, kind: review.kind, units: units)
            }
        } header: {
            Text(verbatim: "Saved now -> new, \(unit)")
        }
    }

    private func totalRow(old: Decimal?, new: Decimal) -> some View {
        let newText = TherapyFormat.number(new, minimumFractionDigits: 2, maximumFractionDigits: 2)
        var text = "Total per day: "
        if let old {
            let oldText = TherapyFormat.number(old, minimumFractionDigits: 2, maximumFractionDigits: 2)
            let percent = TherapyFormat.percent(TherapyCheck.percent(old: old, new: new))
            text += "\(oldText) -> \(newText) U (\(percent))"
        } else {
            text += "\(newText) U"
        }
        return Text(verbatim: text).bold()
    }
}

/// One line of the review: time, old -> new, percent.
struct BaysylReviewRow: View {
    let row: TherapyReview.Row
    let kind: TherapyKind
    let units: GlucoseUnits

    var body: some View {
        let newText = TherapyFormat.value(row.new, kind: kind, units: units)
        let oldText = row.old.map { TherapyFormat.value($0, kind: kind, units: units) } ?? "-"
        let percent = row.percent ?? 0
        let changed = row.old.map { $0 != row.new } ?? true
        HStack {
            Text(verbatim: TherapySchedule.clock(row.minutes))
                .monospacedDigit()
                .frame(width: 56, alignment: .leading)
            Text(verbatim: "\(oldText) -> \(newText)")
                .monospacedDigit()
                .fontWeight(changed ? .semibold : .regular)
            Spacer()
            Text(verbatim: row.percent.map { TherapyFormat.percent($0) } ?? "new step")
                .monospacedDigit()
                .foregroundStyle(percent == 0 ? Color.secondary : (percent > 0 ? Color.orange : Color.blue))
        }
    }
}

// MARK: - History

/// The saved versions of one schedule, newest first. Tapping one shows the review against the saved schedule.
struct BaysylSettingsHistoryList: View {
    let kind: TherapyKind
    let replacesUnsaved: Bool
    let probe: () -> BaysylEditorProbe
    let onLoad: (BaysylSettingsVersion, TherapyReview) -> Void

    @State private var versions: [BaysylSettingsVersion]?
    @State private var built: BaysylEditorProbe?
    @State private var writeFailedAt: Date?

    static let emptyLine =
        "No saved versions yet. Each time this schedule is saved with Settings suggestions on, a copy is kept here "
            + "(the last 50)."
    static let sameLine = "Same as saved now"
    static let unknownSavedLine = "The saved schedule could not be read, so no version can be loaded right now."

    var body: some View {
        List {
            if let versions, let built {
                if let writeFailedAt {
                    Text(verbatim: Self.writeFailedLine(writeFailedAt)).foregroundStyle(Color.orange)
                }
                if built.stored == nil {
                    Text(verbatim: Self.unknownSavedLine).foregroundStyle(Color.orange)
                }
                if versions.isEmpty {
                    Text(verbatim: Self.emptyLine).foregroundStyle(Color.secondary)
                }
                ForEach(versions) { version in
                    NavigationLink {
                        BaysylVersionReview(
                            version: version,
                            kind: kind,
                            probe: built,
                            replacesUnsaved: replacesUnsaved,
                            onLoad: onLoad
                        )
                    } label: {
                        row(version, probe: built)
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(Text(verbatim: "\(kind.title) history"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if built == nil { built = probe() }
            #if DEBUG && targetEnvironment(simulator)
                if let sample = BaysylDebug.sampleSettingsVersions(kind: kind, baseline: built?.stored ?? []) {
                    versions = sample
                    return
                }
            #endif
            BaysylSettingsLedger.shared.versions(kind) { list, failedAt in
                versions = list
                writeFailedAt = failedAt
            }
        }
    }

    static func writeFailedLine(_ date: Date) -> String {
        "The history file could not be read or written at " + BaysylSettingsHistory.noteDate(date)
            + ". Saves since then may be missing from this list."
    }

    static func sourceLine(_ version: BaysylSettingsVersion) -> String {
        var text: String
        switch version.source {
        case .typed: text = "Typed and saved."
        case .before: text = "The schedule before the first save this history saw."
        case .suggestion: text = "Saved from Baysyl suggestion \(version.sourceID ?? "")."
        case .restore:
            text = "Restored from the version of "
                + (version.restoredFrom.map { BaysylSettingsHistory.noteDate($0) } ?? "an earlier time") + "."
        }
        if version.edited { text += " Edited before Save." }
        return text
    }

    private func row(_ version: BaysylSettingsVersion, probe: BaysylEditorProbe) -> some View {
        let sameAsSaved: Bool = probe.stored.map { TherapySchedule.same(version.steps, $0) } ?? false
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: BaysylSettingsHistory.noteDate(version.savedAt)).bold()
                if sameAsSaved {
                    Text(verbatim: Self.sameLine).font(.caption).foregroundStyle(Color.secondary)
                }
            }
            Text(verbatim: BaysylSettingsHistory.summaryLine(version, units: probe.frame.units))
                .font(.footnote)
            Text(verbatim: Self.sourceLine(version))
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }
}

/// The review of one History version. The check runs when this screen is drawn (when the row is tapped), not
/// once per row while the list is drawn.
struct BaysylVersionReview: View {
    let version: BaysylSettingsVersion
    let kind: TherapyKind
    let probe: BaysylEditorProbe
    let replacesUnsaved: Bool
    let onLoad: (BaysylSettingsVersion, TherapyReview) -> Void

    var body: some View {
        BaysylTherapyReviewScreen(
            title: "Version from " + BaysylSettingsHistory.noteDate(version.savedAt),
            details: [BaysylSettingsHistoryList.sourceLine(version)],
            units: probe.frame.units,
            outcome: BaysylRestoreCheck.evaluate(version.steps, kind: kind, stored: probe.stored, frame: probe.frame),
            replacesUnsaved: replacesUnsaved,
            onLoad: { review in onLoad(version, review) }
        )
    }
}

// MARK: - Reading the stock editors (no writes)

// What the tools need from each stock editor: the saved schedule as it shows it, what it holds now, and a probe
// of this moment. Reads only. The one write to an editor is each RootView's `load` closure, which assigns
// `therapyItems`. `baysylStored` (and, for basal, `baysylMaxBasal`) are filled by each state model's own
// `baysylRefreshStored()`, which reads storage without any default standing in.

extension BasalProfileEditor.StateModel {
    /// The saved schedule as the editor shows it (`initialItems` through its own option lists).
    var baysylSavedSteps: [TherapyStep] {
        TherapyEditorMapping.steps(
            indices: initialItems.map { (time: $0.timeIndex, value: $0.rateIndex) },
            timeOptions: timeValues,
            valueOptions: rateValues
        )
    }

    /// What the editor holds now: its `items`, i.e. exactly what its Save would store.
    var baysylCurrentSteps: [TherapyStep] {
        TherapyEditorMapping.steps(
            indices: items.map { (time: $0.timeIndex, value: $0.rateIndex) },
            timeOptions: timeValues,
            valueOptions: rateValues
        )
    }

    func baysylProbe(fresh: Bool) -> BaysylEditorProbe {
        if fresh { baysylRefreshStored() }
        let frame = TherapyEditorFrame(
            kind: .basal,
            timeOptions: timeValues,
            valueOptions: rateValues,
            maxBasal: baysylMaxBasal
        )
        return BaysylEditorProbe(
            frame: frame,
            stored: baysylStored,
            shownSaved: baysylSavedSteps,
            current: baysylCurrentSteps,
            busy: syncInProgress
        )
    }
}

extension ISFEditor.StateModel {
    var baysylSavedSteps: [TherapyStep] {
        TherapyEditorMapping.steps(
            indices: initialItems.map { (time: $0.timeIndex, value: $0.rateIndex) },
            timeOptions: timeValues,
            valueOptions: rateValues
        )
    }

    var baysylCurrentSteps: [TherapyStep] {
        TherapyEditorMapping.steps(
            indices: items.map { (time: $0.timeIndex, value: $0.rateIndex) },
            timeOptions: timeValues,
            valueOptions: rateValues
        )
    }

    func baysylProbe(fresh: Bool) -> BaysylEditorProbe {
        if fresh { baysylRefreshStored() }
        let frame = TherapyEditorFrame(kind: .isf, timeOptions: timeValues, valueOptions: rateValues, units: units)
        return BaysylEditorProbe(
            frame: frame,
            stored: baysylStored,
            shownSaved: baysylSavedSteps,
            current: baysylCurrentSteps,
            busy: false
        )
    }
}

extension CarbRatioEditor.StateModel {
    var baysylSavedSteps: [TherapyStep] {
        TherapyEditorMapping.steps(
            indices: initialItems.map { (time: $0.timeIndex, value: $0.rateIndex) },
            timeOptions: timeValues,
            valueOptions: rateValues
        )
    }

    var baysylCurrentSteps: [TherapyStep] {
        TherapyEditorMapping.steps(
            indices: items.map { (time: $0.timeIndex, value: $0.rateIndex) },
            timeOptions: timeValues,
            valueOptions: rateValues
        )
    }

    func baysylProbe(fresh: Bool) -> BaysylEditorProbe {
        if fresh { baysylRefreshStored() }
        let frame = TherapyEditorFrame(kind: .cr, timeOptions: timeValues, valueOptions: rateValues)
        return BaysylEditorProbe(
            frame: frame,
            stored: baysylStored,
            shownSaved: baysylSavedSteps,
            current: baysylCurrentSteps,
            busy: false
        )
    }
}
