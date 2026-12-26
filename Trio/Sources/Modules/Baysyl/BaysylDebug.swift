import ActivityKit
import SwiftUI
import WidgetKit

// Screenshot aids for the simulator. Nothing in this file exists in a release build or on a device:
// `baysylDebugScreen()` is then an empty modifier and the sample brief is not compiled at all.
//
//   -BaysylSampleBrief 1          show a made-up brief instead of the stored one
//   -BaysylQuietSample 1          the brief shows a made-up "Baysyl quiet since 5:53 am" line
//   -BaysylShowScreen recs        open "Baysyl recommends" over the app
//   -BaysylShowScreen coffee      open the Treatments screen (the Coffee button sits in its preset row)
//   -BaysylCoffeeToast 1          Home opens with a made-up "Coffee logged" line showing (no Note is queued)
//   -BaysylShowScreen addons      open the add-on settings sections over the app
//   -BaysylShowScreen speech      the same, scrolled to the end
//   -BaysylShowScreen health      the Health sections (sharing, workouts on the chart, maximum heart rate),
//                                 scrolled to the end
//   -BaysylShowScreen systems     the sample brief's sections, scrolled to the Systems card
//   -BaysylShowScreen live        the Off-world Live Activity views (lock screen, Dynamic Island) on a mock
//                                 lock screen; add -BaysylLiveCase high|low|stale|lines|simple for other states
//                                 and -BaysylLivePod 90 for a pod that reaches 72 hours in 90 minutes
//   -BaysylPodExpires 90          the Home chart's pod markers, for a pod that reaches 72 hours in 90 minutes
//                                 (-4200 puts the change itself, 72 hours earlier, two hours back on the chart)
//   -BaysylSleepSample 1          the Home chart's sleep bands: a made-up night and a made-up nap
//   -BaysylWorkoutSample 1        the Home chart's workout bands: a made-up 58-minute paddle and 12-minute run,
//                                 each with a made-up heart-rate line
//                                 (nothing is read from Health while this is set)
//   -BaysylShowScreen widgets     the glucose widgets (small, medium, lock-screen) theme on and theme off
//   -BaysylShowScreen basal       open the stock Basal Rates editor (with the History / Baysyl suggestion buttons)
//   -BaysylSettingsSample valid|rejected
//                                 the schedule editors offer a made-up Baysyl suggestion built from the saved
//                                 schedule (+10%, a new 05:00 step; "rejected" adds a +45% step at 02:00), and
//                                 History lists made-up versions. Only the editor's in-memory fields can be
//                                 filled from them; nothing is saved without the editor's own Save.
//   -BaysylSettingsOpen review|history
//                                 the editor opens the suggestion review or the History list by itself
//   -BaysylLiveActivity on|off    start a real Live Activity with made-up content, theme on or off
//                                 (-BaysylLiveCase applies; -BaysylLiveUpdates N then sends N more updates,
//                                 one a second, to measure what one update costs the widget extension)

#if DEBUG && targetEnvironment(simulator)
    enum BaysylDebug {
        static var arguments: [String] { ProcessInfo.processInfo.arguments }

        static var wantsSampleBrief: Bool { arguments.contains("-BaysylSampleBrief") }

        /// `-BaysylQuietSample 1`: the brief shows "Baysyl quiet since 5:53 am" (today, made up).
        static var sampleQuietSince: Date? {
            guard arguments.contains("-BaysylQuietSample") else { return nil }
            return Calendar.current.date(bySettingHour: 5, minute: 53, second: 0, of: Date())
        }

        static var screen: String? {
            guard let index = arguments.firstIndex(of: "-BaysylShowScreen"), index + 1 < arguments.count else {
                return nil
            }
            return arguments[index + 1]
        }

        static let sampleBrief = BaysylBrief(
            updated: Date(timeIntervalSince1970: 1_795_875_600),
            headline: "SAMPLE: flat night, one low after the paddle",
            items: [
                .init(
                    title: "Sample item one",
                    percent: 75,
                    detail: "Made-up text to show how a detail line wraps on this screen."
                ),
                .init(title: "Sample item two", percent: 55, detail: "A second made-up line."),
                .init(title: "Sample item without a percent", percent: nil, detail: "")
            ],
            test: .init(title: "Sample test", predict: "Made-up prediction: peak 150 at 110 minutes."),
            today: "Sample today line.",
            watch: .init(
                now: "Sample: pod hour 60 at 11:42 am",
                tests: [
                    .init(tag: "RUN", action: "Temp target 150 before the mile"),
                    .init(tag: "SLUDGE", action: "No bolus, 60%")
                ]
            ),
            jobs: [
                .init(tag: "5 MIN", last: "running", ok: true),
                .init(tag: "MONITOR", last: "8:40 pm", ok: true),
                .init(tag: "DEEP", last: "9:49 am", ok: false),
                .init(tag: "REVIEW", last: "6:20 am", ok: true)
            ],
            takes: [
                .init(
                    label: "basal@02:00",
                    verdict: .test,
                    to: "0.60",
                    percent: 60,
                    why: "Sample: made-up reason for a night step."
                ),
                .init(
                    label: "basal@10:00",
                    verdict: .test,
                    to: "0.90",
                    percent: 65,
                    why: "Sample: made-up reason for a midday step."
                ),
                .init(label: "basal@14:00", verdict: .keep, to: nil, percent: 50, why: "Sample: holds for now."),
                .init(label: "Enable SMB Always", verdict: .keep, to: nil, percent: 70, why: "Sample: on, on purpose."),
                .init(
                    label: "Max SMB Basal Minutes",
                    verdict: .study,
                    to: nil,
                    percent: nil,
                    why: "Sample: needs a replay first."
                ),
                .init(
                    label: "Max UAM Basal Minutes",
                    verdict: .test,
                    to: "90 min",
                    percent: 40,
                    why: "Sample: made-up suggestion text that wraps onto a second line on a phone."
                )
            ]
        )
    }

    extension BaysylDebug {
        /// `-BaysylWorkoutSample 1`: two made-up workouts in the last three and a half hours. Never real data.
        static func sampleWorkouts(now: Date = Date()) -> [WorkoutMarkers.Item] {
            let paddleEnd = now.addingTimeInterval(-140 * 60)
            let runEnd = now.addingTimeInterval(-45 * 60)
            return [
                WorkoutMarkers.Item(
                    id: UUID(),
                    kind: .paddle,
                    start: paddleEnd.addingTimeInterval(-58 * 60),
                    end: paddleEnd,
                    distanceKm: 8.4,
                    averageHeartRate: 128,
                    maximumHeartRate: 149
                ),
                WorkoutMarkers.Item(
                    id: UUID(),
                    kind: .run,
                    start: runEnd.addingTimeInterval(-12 * 60),
                    end: runEnd,
                    distanceKm: 1.61,
                    averageHeartRate: 152,
                    maximumHeartRate: 171
                )
            ]
        }

        /// Made-up heart-rate lines for the sample workouts: a warm-up, then a wavy plateau near the
        /// workout's average. Never real data.
        static func sampleHeartTraces(for items: [WorkoutMarkers.Item]) -> [UUID: WorkoutMarkers.HeartTrace] {
            var traces: [UUID: WorkoutMarkers.HeartTrace] = [:]
            for item in items {
                let average = item.averageHeartRate ?? 130
                let top = item.maximumHeartRate ?? average + 15
                let count = 240
                let samples = (0 ..< count).map { index -> WorkoutMarkers.HeartPoint in
                    let share = Double(index) / Double(count - 1)
                    let warmUp = 1 - exp(-share * 9)
                    let plateau = average + 6 + (top - average - 8) * share
                    let wave = 5 * sin(share * 21) + 3 * sin(share * 57 + 1)
                    let bpm = 95 + (plateau - 95) * warmUp + wave * warmUp
                    return WorkoutMarkers.HeartPoint(
                        date: item.start.addingTimeInterval(item.duration * share),
                        bpm: min(top, bpm)
                    )
                }
                traces[item.id] = WorkoutMarkers.heartTrace(samples: samples, start: item.start, end: item.end)
            }
            return traces
        }

        static func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }

        static var liveCase: String { value(after: "-BaysylLiveCase") ?? "range" }

        static var settingsSample: String? { value(after: "-BaysylSettingsSample") }
        static var settingsOpen: String? { value(after: "-BaysylSettingsOpen") }

        /// The editor option nearest to `value` (made-up samples only).
        private static func nearest(_ value: Decimal, in options: [Decimal]) -> Decimal {
            options.min(by: { abs($0 - value) < abs($1 - value) }) ?? value
        }

        /// A made-up suggestion built from the saved schedule. Never real advice.
        static func sampleSettingsSuggestion(
            kind: TherapyKind,
            baseline: [TherapyStep],
            frame: TherapyEditorFrame
        ) -> BaysylSettingsSuggestion? {
            guard let mode = settingsSample, !baseline.isEmpty else { return nil }
            let up = Decimal(string: "1.1")!
            var steps = baseline.map { TherapyStep(minutes: $0.minutes, value: nearest($0.value * up, in: frame.valueOptions)) }
            if !steps.contains(where: { $0.minutes == 300 }), let at5 = TherapySchedule.value(at: 300, in: baseline) {
                steps.append(TherapyStep(minutes: 300, value: nearest(at5 * Decimal(string: "1.15")!, in: frame.valueOptions)))
            }
            if mode == "rejected", let at2 = TherapySchedule.value(at: 120, in: baseline) {
                steps.removeAll { $0.minutes == 120 }
                steps.append(TherapyStep(minutes: 120, value: nearest(at2 * Decimal(string: "1.45")!, in: frame.valueOptions)))
            }
            steps.sort { $0.minutes < $1.minutes }
            return BaysylSettingsSuggestion(
                id: "\(kind.rawValue)-sample-1202a",
                type: kind.rawValue,
                createdAt: Date().addingTimeInterval(-2 * 60 * 60),
                reason: "SAMPLE: made-up suggestion for a screenshot. Overnight +10%, and a new step at 05:00.",
                steps: steps
            )
        }

        /// Made-up History entries built from the saved schedule.
        static func sampleSettingsVersions(kind: TherapyKind, baseline: [TherapyStep]) -> [BaysylSettingsVersion]? {
            guard settingsSample != nil, !baseline.isEmpty else { return nil }
            let day: TimeInterval = 24 * 60 * 60
            func scaled(_ factor: String) -> [TherapyStep] {
                baseline.map { TherapyStep(minutes: $0.minutes, value: $0.value * Decimal(string: factor)!) }
            }
            let now = Date()
            return [
                BaysylSettingsVersion(
                    id: UUID(),
                    savedAt: now.addingTimeInterval(-1 * day),
                    kind: kind,
                    steps: baseline,
                    source: .typed
                ),
                BaysylSettingsVersion(
                    id: UUID(), savedAt: now.addingTimeInterval(-3 * day), kind: kind, steps: scaled("0.9"),
                    source: .suggestion, sourceID: "\(kind.rawValue)-sample-1129a"
                ),
                BaysylSettingsVersion(
                    id: UUID(), savedAt: now.addingTimeInterval(-5 * day), kind: kind, steps: scaled("0.95"),
                    source: .restore, restoredFrom: now.addingTimeInterval(-9 * day), edited: true
                ),
                BaysylSettingsVersion(
                    id: UUID(),
                    savedAt: now.addingTimeInterval(-9 * day),
                    kind: kind,
                    steps: scaled("0.95"),
                    source: .before
                )
            ]
        }

        /// Made-up Live Activity content. Never real data.
        static func liveState(
            _ name: String = liveCase,
            offworld: Bool = true,
            detailed: Bool = true,
            now: Date = Date(),
            step: Int = 0
        ) -> LiveActivityAttributes.ContentState {
            // Six hours of 5-minute readings: a calm start, a rise over the high line, a dip under the low
            // line, and back into range. `step` shifts the newest value so that consecutive states differ.
            let count = 72
            var values: [Int] = (0 ..< count).map { index in
                let t = Double(index) / Double(count - 1)
                let rise = 95 * exp(-pow((t - 0.42) / 0.11, 2))
                let dip = -62 * exp(-pow((t - 0.72) / 0.07, 2))
                return Int(118 + rise + dip + 6 * sin(t * 21))
            }
            let newest: Int
            switch name {
            case "high": newest = 214
            case "low": newest = 62
            default: newest = 146
            }
            for back in 0 ..< 8 {
                let weight = Double(8 - back) / 8
                values[count - 1 - back] = Int(Double(values[count - 1 - back]) * (1 - weight) + Double(newest) * weight)
            }
            values[count - 1] = newest + step
            let reading = now.addingTimeInterval(-120)
            let chart = values.enumerated().map { index, value in
                LiveActivityAttributes.ChartItem(
                    value: Decimal(value),
                    date: reading.addingTimeInterval(Double(index - (count - 1)) * 300)
                )
            }
            let drift = name == "high" ? -3 : (name == "low" ? 4 : 1)
            let middle = (0 ..< 24).map { newest + $0 * drift }
            let lines = name == "lines"
            let detail = LiveActivityAttributes.ContentAdditionalState(
                chart: chart,
                rotationDegrees: 0,
                cob: 14,
                iob: 2.5,
                tdd: 38.4,
                isOverrideActive: name == "high",
                overrideName: "Exercise",
                overrideDate: now.addingTimeInterval(-3600),
                overrideDuration: 120,
                overrideTarget: 150,
                isTempTargetActive: name == "low",
                tempTargetName: "Pre-paddle",
                tempTargetDate: now.addingTimeInterval(-1800),
                tempTargetDuration: 90,
                tempTargetTarget: 140,
                // The order on Bryan's phone: glucose with its change, IOB, COB, updated.
                widgetItems: [.currentGlucose, .iob, .cob, .updatedLabel],
                minForecast: lines ? [] : middle.enumerated().map { $0.element - $0.offset * 2 },
                maxForecast: lines ? [] : middle.enumerated().map { $0.element + $0.offset * 3 },
                forecastLines: lines ? [
                    .init(type: "iob", values: middle.enumerated().map { $0.element - $0.offset * 2 }),
                    .init(type: "cob", values: middle.enumerated().map { $0.element + $0.offset * 2 }),
                    .init(type: "uam", values: middle.enumerated().map { $0.element + $0.offset }),
                    .init(type: "zt", values: middle.enumerated().map { $0.element - $0.offset * 3 })
                ] : [],
                forecastDisplayType: lines ? "lines" : "cone"
            )
            return LiveActivityAttributes.ContentState(
                unit: "mg/dL",
                bg: "\(newest + step)",
                direction: name == "high" ? "↑↑" : (name == "low" ? "↘︎" : "→"),
                change: name == "high" ? "+12" : (name == "low" ? "-7" : "+1"),
                date: now.addingTimeInterval(-180),
                highGlucose: 180,
                lowGlucose: 70,
                target: 100,
                glucoseColorScheme: "staticColor",
                useDetailedViewIOS: detailed && name != "simple",
                useDetailedViewWatchOS: false,
                detailedViewState: detail,
                isInitialState: false,
                offworld: offworld ? true : nil,
                // `-BaysylLivePod 90`: a pod that reaches 72 hours in 90 minutes.
                podExpiresAt: value(after: "-BaysylLivePod").flatMap(Double.init).map { now.addingTimeInterval($0 * 60) }
            )
        }

        /// `-BaysylLiveActivity on|off`: a real Live Activity with made-up content, so the lock screen and the
        /// Dynamic Island can be photographed with the theme on and off, and the extension's cost measured.
        static func startSampleLiveActivityIfAsked() {
            guard let mode = value(after: "-BaysylLiveActivity") else { return }
            let offworld = mode == "on"
            let updates = Int(value(after: "-BaysylLiveUpdates") ?? "") ?? 0
            Task { @MainActor in
                for activity in Activity<LiveActivityAttributes>.activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                do {
                    let activity = try Activity.request(
                        attributes: LiveActivityAttributes(startDate: Date()),
                        content: ActivityContent(
                            state: liveState(offworld: offworld),
                            staleDate: Date().addingTimeInterval(3600)
                        ),
                        pushType: nil
                    )
                    print("BaysylDebug: sample Live Activity \(activity.id), offworld \(offworld)")
                    // Keeps the updates going for about half a minute after the app is sent to the background
                    // (the activity is only drawn, and so only costs the extension anything, when it is on show).
                    let background = UIApplication.shared.beginBackgroundTask(withName: "BaysylDebug live updates")
                    defer { UIApplication.shared.endBackgroundTask(background) }
                    for step in 0 ..< updates {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        await activity.update(ActivityContent(
                            state: liveState(offworld: offworld, step: step % 5 + 1),
                            staleDate: Date().addingTimeInterval(3600)
                        ))
                    }
                    print("BaysylDebug: sent \(updates) updates")
                } catch {
                    print("BaysylDebug: sample Live Activity failed: \(error)")
                }
            }
        }
    }

    /// The Off-world Live Activity views on a mock lock screen and a mock Dynamic Island. The views are the
    /// ones the widget extension draws; the surfaces around them (card shape, island) are stand-ins.
    private struct BaysylLivePreview: View {
        private func card(_ name: String, stale: Bool = false, detailed: Bool = true) -> some View {
            let state = BaysylDebug.liveState(name, detailed: detailed)
            let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
            return Group {
                if state.useDetailedViewIOS {
                    OffworldLiveDetailedView(state: state, isStale: stale, numberColor: OffworldLive.numberColor(state))
                } else {
                    OffworldLiveSimpleView(state: state, isStale: stale, numberColor: OffworldLive.numberColor(state))
                }
            }
            .modifier(OffworldLiveSurface(state: state, shape: shape))
            .clipShape(shape)
            .fixedSize(horizontal: false, vertical: true)
        }

        private func island(_ name: String) -> some View {
            let state = BaysylDebug.liveState(name)
            let color = OffworldLive.numberColor(state)
            return VStack(spacing: 10) {
                // Expanded.
                VStack(spacing: 6) {
                    HStack {
                        OffworldLiveIsland.ExpandedLeading(state: state, isStale: false, numberColor: color)
                        Spacer()
                        OffworldLiveIsland.ExpandedCenter(state: state, isStale: false)
                        Spacer()
                        OffworldLiveIsland.ExpandedTrailing(state: state, isStale: false)
                    }
                    OffworldLiveChart(state: state).frame(height: 84)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 42, style: .continuous).fill(Color.black))
                // Compact, around the camera.
                HStack(spacing: 0) {
                    OffworldLiveIsland.CompactLeading(state: state, isStale: false, numberColor: color)
                    Spacer().frame(width: 122)
                    OffworldLiveIsland.CompactTrailing(state: state, isStale: false)
                }
                .padding(.horizontal, 8)
                .frame(height: 37)
                .background(Capsule().fill(Color.black))
            }
        }

        var body: some View {
            let one = BaysylDebug.value(after: "-BaysylLiveCase")
            ScrollView {
                VStack(spacing: 14) {
                    if let one {
                        card(one, stale: one == "stale")
                        island(one)
                    } else {
                        card("range")
                        card("high")
                        card("low")
                        card("lines", stale: true)
                        card("range", detailed: false)
                        island("range")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 20)
            }
            .background(
                LinearGradient(
                    colors: [Color(red: 0.76, green: 0.66, blue: 0.46), Color(red: 0.50, green: 0.44, blue: 0.33)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            )
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    /// The glucose widgets in stand-in containers, theme on first, then theme off. Made-up values.
    private struct BaysylWidgetPreview: View {
        private func display(themed: Bool, glucose: Int = 146) -> TrioWidgetDisplay {
            let now = Date()
            let state = BaysylDebug.liveState(glucose >= 180 ? "high" : (glucose <= 70 ? "low" : "range"), now: now)
            let recent = state.detailedViewState.chart.suffix(36).map {
                TrioWidgetSnapshot.Point(date: $0.date, mgdL: Int(OffworldLive.double($0.value)))
            }
            return TrioWidgetDisplay(
                snapshot: TrioWidgetSnapshot(
                    glucose: state.bg,
                    glucoseMgdL: glucose,
                    unit: "mg/dL",
                    direction: state.direction,
                    delta: state.change,
                    readingDate: now.addingTimeInterval(-120),
                    low: 70,
                    high: 180,
                    offworld: themed,
                    iob: "2.5 U",
                    cob: "14 g",
                    recent: recent
                ),
                at: now
            )
        }

        private func widget(_ family: WidgetFamily, themed: Bool, glucose: Int = 146) -> some View {
            let display = display(themed: themed, glucose: glucose)
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            let size: CGSize = family == .systemMedium ? CGSize(width: 338, height: 158) : CGSize(width: 158, height: 158)
            return TrioGlucoseWidgetContent(display: display, family: family, now: Date())
                .padding(16)
                .frame(width: size.width, height: size.height)
                .background(TrioGlucoseWidgetBackground(display: display, family: family))
                .containerShape(shape)
                .clipShape(shape)
                .environment(\.colorScheme, .dark)
        }

        private func accessory(_ family: WidgetFamily, themed: Bool) -> some View {
            TrioGlucoseWidgetContent(display: display(themed: themed), family: family, now: Date())
                .frame(width: family == .accessoryCircular ? 72 : 160, height: 72)
                .foregroundStyle(.white)
        }

        var body: some View {
            ScrollView {
                VStack(spacing: 14) {
                    widget(.systemMedium, themed: true)
                    HStack(spacing: 14) {
                        widget(.systemSmall, themed: true)
                        widget(.systemSmall, themed: true, glucose: 62)
                    }
                    HStack(spacing: 14) {
                        accessory(.accessoryRectangular, themed: true)
                        accessory(.accessoryCircular, themed: true)
                    }
                    Divider()
                    widget(.systemMedium, themed: false)
                    HStack(spacing: 14) {
                        widget(.systemSmall, themed: false)
                        accessory(.accessoryRectangular, themed: false)
                    }
                }
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .background(Color(red: 0.42, green: 0.38, blue: 0.30).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private struct BaysylDebugScreen: ViewModifier {
        let appState: AppState
        @State private var shown = BaysylDebug.screen

        func body(content: Content) -> some View {
            content
                .onAppear {
                    BaysylDebug.startSampleLiveActivityIfAsked()
                    if BaysylDebug.arguments.contains(where: { $0.hasPrefix("-Baysyl") }) {
                        // The branch warning is an alert on the same root view; while it is up the cover cannot open.
                        DevelopmentBranchAlerter.shared.acknowledge()
                        DevelopmentBranchAlerter.shared.isPresented = false
                    }
                }
                .fullScreenCover(isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } })) {
                    NavigationStack {
                        switch shown {
                        case "live":
                            BaysylLivePreview()
                        case "widgets":
                            BaysylWidgetPreview()
                        case "recs":
                            BaysylRecsView()
                        case "basal":
                            // The real Basal Rates editor, for the History and Baysyl suggestion buttons.
                            BasalProfileEditor.RootView(resolver: TrioApp.resolver)
                        case "smb":
                            // The real SMB settings page, for Baysyl's take under each setting.
                            SMBSettings.RootView(resolver: TrioApp.resolver)
                                .environment(SettingsSearchHighlight())
                        case "coffee":
                            // The real Treatments screen, for the Coffee button in the preset row.
                            Treatments.RootView(resolver: TrioApp.resolver)
                        case "systems":
                            // The sample brief alone, scrolled to its last section (the Systems card).
                            ScrollViewReader { proxy in
                                List {
                                    BaysylBriefSections(brief: BaysylDebug.sampleBrief)
                                    Color.clear.frame(height: 1).id("end")
                                }
                                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        case "health":
                            ScrollViewReader { proxy in
                                List {
                                    HealthShareSettingsSection()
                                    Color.clear.frame(height: 1).id("end")
                                }
                                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        case "speech":
                            ScrollViewReader { proxy in
                                List {
                                    BaysylAddOnsSettingsSection()
                                    Color.clear.frame(height: 1).id("end")
                                }
                                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        default:
                            List { BaysylAddOnsSettingsSection() }
                        }
                    }
                    .environment(appState)
                }
        }
    }
#endif

extension View {
    @ViewBuilder func baysylDebugScreen(_ appState: AppState) -> some View {
        #if DEBUG && targetEnvironment(simulator)
            modifier(BaysylDebugScreen(appState: appState))
        #else
            self
        #endif
    }
}
