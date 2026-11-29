import Charts
import SwiftUI
import WatchKit

struct TrioMainWatchView: View {
    @State private var state = WatchState()
    @Environment(\.scenePhase) private var scenePhase

    // misc
    @State private var currentPage: Int = 0
    @State private var rotationDegrees: Double = 0.0
    @State private var showingTempTargetSheet = false
    /// Off-world only: counts up when the app comes to the front or a page appears; plays the glitch reveal.
    @State private var glitchTick = 0

    // view visbility
    @State private var showingTreatmentMenuSheet: Bool = false
    @State private var showingOverrideSheet: Bool = false
    // navigation flag for meal bolus combo
    @State private var continueToBolus = false
    @State private var navigationPath = NavigationPath()

    // treatments
    @State private var selectedTreatment: TreatmentOption?

    var isWatchStateDated: Bool {
        #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-BaysylSampleState") { return false }
        #endif
        // If `lastWatchStateUpdate` is nil, treat as "dated"
        guard let lastUpdateTimestamp = state.lastWatchStateUpdate else {
            return true
        }
        let now = Date().timeIntervalSince1970
        let secondsSinceUpdate = now - lastUpdateTimestamp
        // Return true if last update older than 5 min, so 1 loop cycle
        return secondsSinceUpdate > 5 * 60
    }

    var isSessionUnreachable: Bool {
        #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-BaysylSampleState") { return false }
        #endif
        guard let session = state.session else {
            return true // No session at all => unreachable
        }
        // Return true if not .activated OR not reachable
        return session.activationState != .activated
    }

    // Active adjustment indicator
    private func isAdjustmentActive<T>(for presets: [T], predicate: (T) -> Bool) -> Bool {
        let sortedPresets = presets.sorted { predicate($0) && !predicate($1) }
        return !sortedPresets.isEmpty && sortedPresets.first(where: predicate) != nil
    }

    private var isTempTargetActive: Bool {
        isAdjustmentActive(for: state.tempTargetPresets) { $0.isEnabled }
    }

    private var isOverrideActive: Bool {
        isAdjustmentActive(for: state.overridePresets) { $0.isEnabled }
    }

    /// Off-world only: moving decoration is allowed on the main pages (theme on, no sheet or pushed screen
    /// over them). Scene phase, the dimmed always-on state and Reduce Motion are checked where it is drawn.
    private var effectsOn: Bool {
        state.offworldTheme && navigationPath.isEmpty
            && !showingTreatmentMenuSheet && !showingOverrideSheet && !showingTempTargetSheet
    }

    // Computed so the main page follows the Off-world flag as soon as the phone sends it.
    private var trioBackgroundColor: LinearGradient {
        _ = state.offworldTheme
        return LinearGradient(
            gradient: Gradient(colors: [Color.bgDarkBlue, Color.bgDarkerDarkBlue]),
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            TabView(selection: $currentPage) {
                // Page 1: Current glucose trend in "BG bobble"
                ZStack {
                    GlucoseTrendView(
                        state: state,
                        rotationDegrees: rotationDegrees,
                        isWatchStateDated: isWatchStateDated || isSessionUnreachable,
                        motion: effectsOn && currentPage == 0,
                        glitchTick: glitchTick
                    )

                    if state.showSyncingAnimation {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(
                                Color.primary,
                                state.offworldTheme ? WatchOffworldTheme.cyan : Color.tabBar,
                                Color.clear
                            )
                            .symbolEffect(
                                .variableColor.iterative,
                                options: .repeating,
                                value: state.showSyncingAnimation
                            )
                            .watchOffworldIconGlow(WatchOffworldTheme.cyan, active: state.offworldTheme)
                            .position(
                                x: 20,
                                y: (WKInterfaceDevice.current().screenBounds.height / 4) -
                                    7 // Font .body == 14, so half of default size for the SF Symbol image
                            )
                    }
                }.tag(0)

                // Page 2: Glucose chart
                GlucoseChartView(
                    state: state,
                    glucoseValues: state.glucoseValues,
                    motion: effectsOn && currentPage == 1,
                    glitchTick: glitchTick
                )
                .tag(1)

                // Page 3: Today's glucose summary (display only)
                TodayStatsView(
                    timeInRange: state.todayTimeInRange,
                    average: state.todayAverageGlucose,
                    percentLow: state.todayPercentLow,
                    highest: state.todayHighestGlucose,
                    lowest: state.todayLowestGlucose,
                    offworldTheme: state.offworldTheme,
                    isDated: isWatchStateDated || isSessionUnreachable,
                    motion: effectsOn && currentPage == 2,
                    glitchTick: glitchTick
                )
                .tag(2)

                // Page 4: Baysyl's next test and the other tests (display only). A scroll view: the vertical-page
                // tab view scrolls it to its end with the Digital Crown before moving to another page.
                BaysylBriefWatchView(
                    brief: state.baysylBrief,
                    offworldTheme: state.offworldTheme,
                    motion: effectsOn && currentPage == 3,
                    glitchTick: glitchTick
                )
                .tag(3)
            }
            .onAppear {
                /// Hard reset variables when main view appears
                /// Reset `bolusAmount` and `recommendedBolus` to ensure no stale / old value is set when user opens bolus input or meal combo the next time.
                state.bolusAmount = 0
                state.recommendedBolus = 0
                #if DEBUG && targetEnvironment(simulator)
                    // Screenshot aid, simulator debug builds only: `-BaysylSampleBrief 1 -BaysylStartPage 3`
                    // (also `-BaysylOneTest 1`, `-BaysylScrollEnd 1`; the theme: `-bryan.theme.offworld YES`).
                    let arguments = ProcessInfo.processInfo.arguments
                    if arguments.contains("-BaysylSampleBrief") {
                        state.baysylBrief = arguments.contains("-BaysylOneTest")
                            ? WatchBaysylBrief(dictionary: [
                                WatchMessageKeys.baysylBriefNow: "Sample: one test today",
                                WatchMessageKeys.baysylBriefTests: [[
                                    WatchMessageKeys.baysylBriefTestTag: "SLUDGE",
                                    WatchMessageKeys.baysylBriefTestDo: "No bolus, 60%"
                                ]],
                                WatchMessageKeys.baysylBriefUpdated: Date().timeIntervalSince1970
                            ])
                            : WatchBaysylBrief.sample
                    }
                    if arguments.contains("-BaysylActivePreset") {
                        // A running override and temp target, so the lit buttons can be photographed.
                        state.overridePresets = [OverridePresetWatch(name: "Sample", isEnabled: true)]
                        state.tempTargetPresets = [TempTargetPresetWatch(name: "Sample", isEnabled: true)]
                    }
                    if arguments.contains("-BaysylSampleState") {
                        // Made-up numbers so the pages can be photographed without a phone.
                        state.currentGlucose = "112"
                        state.currentGlucoseColorString = "#2EF2FF"
                        state.delta = "+2"
                        state.trend = "Flat"
                        state.iob = "1.25"
                        state.cob = "7"
                        state.lastLoopTime = "2 min"
                        state.todayTimeInRange = "87%"
                        state.todayAverageGlucose = "123"
                        state.todayPercentLow = "2%"
                        state.todayHighestGlucose = "201"
                        state.todayLowestGlucose = "64"
                        // Low, in range and high readings (with one gap), thresholds and a forecast, so the
                        // chart's colours can be photographed.
                        let now = Date()
                        state.chartLowGlucose = 70
                        state.chartHighGlucose = 180
                        state.glucoseValues = (0 ..< 30).compactMap { index in
                            guard !(9 ... 11).contains(index) else { return nil }
                            let value = 125 + 80 * sin(Double(index) / 4.6 + 0.9)
                            return (
                                date: now.addingTimeInterval(Double(index - 29) * 300),
                                glucose: value,
                                color: value >= 180 ? WatchOffworldTheme.amber
                                    : (value <= 70 ? Color.loopRed : WatchOffworldTheme.cyan)
                            )
                        }
                        let last = state.glucoseValues.last?.glucose ?? 112
                        if let index = arguments.firstIndex(of: "-BaysylForecast"), index + 1 < arguments.count {
                            state.showForecast = true
                            state.forecastStartDate = now
                            state.isForecastCone = arguments[index + 1] == "cone"
                            state.forecastConeMin = (0 ..< 18).map { last - Double($0) * 2.2 }
                            state.forecastConeMax = (0 ..< 18).map { last + Double($0) * 3.5 }
                            state.forecastLines = [
                                "iob": (0 ..< 18).map { last - Double($0) * 2.2 },
                                "zt": (0 ..< 18).map { last - Double($0) * 0.8 },
                                "cob": (0 ..< 18).map { last + Double($0) * 1.6 },
                                "uam": (0 ..< 18).map { last + Double($0) * 3.5 }
                            ]
                        }
                    }
                    if let index = arguments.firstIndex(of: "-BaysylStartPage"), index + 1 < arguments.count,
                       let page = Int(arguments[index + 1]), (0 ... 3).contains(page)
                    {
                        currentPage = page
                    }
                #endif
            }
            .background {
                ZStack {
                    trioBackgroundColor
                    // Off-world: faint rain behind every page. One Canvas for all four pages; not in the view
                    // tree with the theme off, the scene inactive, the display dimmed or Reduce Motion on.
                    if state.offworldTheme { WatchOffworldRain(onScreen: effectsOn) }
                }
                .ignoresSafeArea()
            }
            .onChange(of: currentPage) { _, _ in glitchTick += 1 }
            // Off-world: the glitch also replays every so often while the screen is awake (Bryan, Nov 28: "I want it
            // to glitch every so often"). The task exists only while effects are on: it is cancelled when the
            // scene goes inactive, the display dims, Reduce Motion is on, a sheet covers the page or the theme is off.
            .task(id: effectsOn) {
                guard effectsOn else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64.random(in: 9_000_000_000 ... 22_000_000_000))
                    if Task.isCancelled { break }
                    glitchTick += 1
                }
            }
            // No `digitalCrownRotation` binding on the tab view (stock Trio had one, 0 through 2): on watchOS 10
            // and later the vertical-page style turns pages with the Digital Crown by itself, and only without a
            // competing binding does it hand the crown to a page's scroll view until that page reaches its end.
            .tabViewStyle(.verticalPage)
            .onChange(of: scenePhase) { _, newScenePhase in
                // Wrist raise or reopening the app: ask the phone for a fresh display state.
                // (Handled here, not in TrioWatchApp, because this view owns the WatchState.)
                if newScenePhase == .active {
                    glitchTick += 1
                    state.refreshWatchStateOnForeground()
                }
            }
            .onChange(of: state.trend) { _, newTrend in
                withAnimation {
                    updateRotation(for: newTrend)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    VStack {
                        // Off-world: the phone theme's colour roles (violet = insulin), a neon line glyph with a
                        // soft glow, warm-white digits, a small HUD frame behind. Same value, same place.
                        Image(systemName: state.offworldTheme ? "syringe" : "syringe.fill")
                            .foregroundStyle(state.offworldTheme ? WatchOffworldTheme.violet : Color.insulin)
                            .watchOffworldIconGlow(WatchOffworldTheme.violet, active: state.offworldTheme)
                            .watchOffworldGlitch(trigger: glitchTick, active: state.offworldTheme, onScreen: effectsOn)

                        Text(isWatchStateDated || isSessionUnreachable ? "--" : state.iob ?? "--")
                            .foregroundStyle(
                                isWatchStateDated ? Color.secondary
                                    : (state.offworldTheme ? WatchOffworldTheme.ink : Color.white)
                            )
                            .watchOffworldDigits(active: state.offworldTheme)
                            .frame(alignment: .leading)
                            .minimumScaleFactor(0.5)
                    }
                    .font(.caption2)
                    .watchOffworldHUDFrame(active: state.offworldTheme)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    VStack {
                        // Off-world: bright gold = carbs, as on the phone.
                        Image(systemName: "fork.knife")
                            .foregroundStyle(state.offworldTheme ? WatchOffworldTheme.carbGold : Color.orange)
                            .watchOffworldIconGlow(WatchOffworldTheme.carbEdge, active: state.offworldTheme)
                            .watchOffworldGlitch(trigger: glitchTick, active: state.offworldTheme, onScreen: effectsOn)

                        Text(isWatchStateDated || isSessionUnreachable ? "--" : state.cob ?? "--")
                            .foregroundStyle(
                                isWatchStateDated || isSessionUnreachable ? Color.secondary
                                    : (state.offworldTheme ? WatchOffworldTheme.ink : Color.white)
                            )
                            .watchOffworldDigits(active: state.offworldTheme)
                            .frame(alignment: .trailing)
                            .minimumScaleFactor(0.5)
                    }
                    .font(.caption2)
                    .watchOffworldHUDFrame(active: state.offworldTheme)
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    if state.offworldTheme {
                        // Off-world look of the same three buttons: same order, same actions, same
                        // disabled rule. Only the drawing differs (see `WatchOffworldBarButtonStyle`).
                        Button {
                            showingOverrideSheet = true
                        } label: {
                            Image(systemName: "clock.arrow.2.circlepath")
                        }
                        .buttonStyle(WatchOffworldBarButtonStyle(kind: .side(isOn: isOverrideActive)))
                        .disabled(isWatchStateDated || isSessionUnreachable)

                        Button {
                            showingTreatmentMenuSheet = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(WatchOffworldBarButtonStyle(kind: .plus))
                        .disabled(isWatchStateDated || isSessionUnreachable)

                        Button {
                            showingTempTargetSheet = true
                        } label: {
                            Image(systemName: "target")
                        }
                        .buttonStyle(WatchOffworldBarButtonStyle(kind: .side(isOn: isTempTargetActive)))
                        .disabled(isWatchStateDated || isSessionUnreachable)
                    } else {
                        Button {
                            showingOverrideSheet = true
                        } label: {
                            Image(systemName: "clock.arrow.2.circlepath")
                                .foregroundStyle(Color.primary, isOverrideActive ? Color.primary : Color.purple)
                        }
                        .tint(isOverrideActive ? Color.purple : nil)
                        .disabled(isWatchStateDated || isSessionUnreachable)

                        Button {
                            showingTreatmentMenuSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .foregroundStyle(Color.bgDarkerDarkBlue)
                        }
                        .controlSize(.large)
                        .buttonStyle(WatchOSButtonStyle(deviceType: state.deviceType))
                        .disabled(isWatchStateDated || isSessionUnreachable)

                        Button {
                            showingTempTargetSheet = true
                        } label: {
                            Image(systemName: "target")
                                .foregroundStyle(isTempTargetActive ? Color.primary : Color.loopGreen.opacity(0.75))
                        }
                        .tint(isTempTargetActive ? Color.loopGreen.opacity(0.75) : nil)
                        .disabled(isWatchStateDated || isSessionUnreachable)
                    }
                }
            }
            .fullScreenCover(isPresented: $showingTreatmentMenuSheet) {
                TreatmentMenuView(deviceType: state.deviceType, selectedTreatment: $selectedTreatment) {
                    handleTreatmentSelection()
                }
                .onAppear {
                    // reset the conditional navigation flag when opening
                    continueToBolus = false
                }
            }
            .sheet(isPresented: $showingOverrideSheet) {
                OverridePresetsView(
                    state: state,
                    overridePresets: state.overridePresets
                ) {
                    showingOverrideSheet = false
                    navigationPath.append(NavigationDestinations.acknowledgmentPending)
                }
            }
            .sheet(isPresented: $showingTempTargetSheet) {
                TempTargetPresetsView(
                    state: state,
                    tempTargetPresets: state.tempTargetPresets
                ) {
                    showingTempTargetSheet = false
                    navigationPath.append(NavigationDestinations.acknowledgmentPending)
                }
            }
            .navigationDestination(for: NavigationDestinations.self) { destination in
                switch destination {
                case .acknowledgmentPending:
                    AcknowledgementPendingView(
                        navigationPath: $navigationPath,
                        state: state,
                        shouldNavigateToRoot: $state.shouldNavigateToRoot
                    )
                case .carbsInput:
                    CarbsInputView(
                        navigationPath: $navigationPath,
                        state: state,
                        continueToBolus: continueToBolus
                    )
                case .bolusInput:
                    BolusInputView(
                        navigationPath: $navigationPath,
                        state: state
                    )
                case .bolusConfirm:
                    BolusConfirmationView(
                        navigationPath: $navigationPath,
                        state: state,
                        bolusAmount: $state.bolusAmount,
                        confirmationProgress: $state.confirmationProgress
                    )
                }
            }
            .onChange(of: navigationPath) { _, newPath in
                if newPath.isEmpty {
                    // Reset conditional view navigation when returning to root view
                    continueToBolus = false
                }
            }
        }
        .ignoresSafeArea()
    }

    private func updateRotation(for trend: String?) {
        switch trend {
        case "DoubleUp",
             "SingleUp":
            rotationDegrees = -90
        case "FortyFiveUp":
            rotationDegrees = -45
        case "Flat":
            rotationDegrees = 0
        case "FortyFiveDown":
            rotationDegrees = 45
        case "DoubleDown",
             "SingleDown":
            rotationDegrees = 90
        default:
            rotationDegrees = 0
        }
    }

    private func handleTreatmentSelection() {
        showingTreatmentMenuSheet = false // Dismiss the sheet

        guard let treatment = selectedTreatment else { return }

        switch treatment {
        case .meal:
            navigationPath.append(NavigationDestinations.carbsInput)
        case .bolus:
            // Reset carbs amount when directly going to bolus input
            state.carbsAmount = 0
            navigationPath.append(NavigationDestinations.bolusInput)
        case .mealBolusCombo:
            continueToBolus = true // Explicitely set subsequent view navigation
            navigationPath.append(NavigationDestinations.carbsInput)
        }
    }
}

#Preview {
    TrioMainWatchView()
}
