import Charts
import CoreData
import OmnipodKit
import SwiftUI

let calendar = Calendar.current

/// Shared generator for the light tick emitted when a scrub lands on a glucose reading.
/// File-scoped so it isn't a stored view property (which would be re-created per body
/// evaluation) and stays prepared across ticks.
private let scrubPointHaptic = UISelectionFeedbackGenerator()

/// The Home screen chart stack (basal / glucose / COB-IOB).
///
/// Rendering strategy: the three charts are laid out ONCE per (data, zoom) change onto a
/// wide fixed canvas spanning the full chart domain — the same render economics as the
/// original ScrollView implementation, which is the only approach that stays smooth at
/// real-world data volumes. Panning translates that canvas with a pure `.offset` transform
/// (zero re-layout), driven by this shell's gesture layer: one-finger drag pans (with
/// momentum), two-finger magnify zooms continuously, and a stationary press inspects.
/// Gestures work identically over all three strips, which also makes desync between the
/// strips structurally impossible.
///
/// `MainChartCanvas` is deliberately a separate child view whose stored properties do NOT
/// include the pan position; SwiftUI therefore skips its body while panning, so the chart
/// content is never re-evaluated mid-gesture.
struct MainChartView: View {
    var geo: GeometryProxy
    /// Height allocated to the chart stack by the Home layout (the flexible
    /// remainder after the fixed zones).
    var chartHeight: CGFloat
    var units: GlucoseUnits
    var highGlucose: Decimal
    var lowGlucose: Decimal
    var currentGlucoseTarget: Decimal
    var glucoseColorScheme: GlucoseColorScheme
    var displayXgridLines: Bool
    var displayYgridLines: Bool
    var thresholdLines: Bool
    var state: Home.StateModel

    @Environment(\.colorScheme) var colorScheme

    /// Date under the finger while inspecting, else nil. Owned by Home, which draws the
    /// readout in the meal slot; the chart only writes it.
    @Binding var selection: Date?

    @State var mainChartHasInitialized = false

    // MARK: - Continuous zoom / pan state

    /// Length of the visible x-axis window in seconds. Driven exclusively by the pinch gesture.
    @State var visibleSeconds: TimeInterval = MainChartHelper.Config.defaultVisibleSeconds

    /// Date at the leading (left) edge of the visible window. Owned by the gesture layer;
    /// panning only changes this value, which translates the pre-laid-out canvas.
    @State var scrollPosition = Date.now
        .addingTimeInterval(-MainChartHelper.Config.defaultVisibleSeconds)

    /// Rendered slice of the domain. The canvas covers only this window (visible
    /// ± `Config.renderWindowPadFactor` viewports), bounding canvas width and
    /// per-layout cost no matter how long the data domain grows.
    @State private var renderWindowStart = Date.now
        .addingTimeInterval(-MainChartHelper.Config.defaultVisibleSeconds * 2.5)
    @State private var renderWindowEnd = Date.now
        .addingTimeInterval(MainChartHelper.Config.defaultVisibleSeconds * 1.5)

    /// Horizontal stretch applied while a pinch is live. The zoom itself is
    /// committed once, on release; between touch-down and release the canvas
    /// is only transformed, never re-laid.
    @State private var pinchScale: CGFloat = 1

    /// Captured at pinch start so the zoom stays anchored under the pinch centroid.
    @State private var pinchAnchor: (
        visibleAtStart: TimeInterval,
        anchorDate: Date,
        anchorFraction: CGFloat
    )?

    /// Leading edge captured when a one-finger drag transitions from inspecting to panning.
    @State private var panBaseline: Date?

    /// True once a held press has engaged inspect; from then on finger movement scrubs
    /// the selection instead of panning, until the finger lifts.
    @State private var isInspectLatched = false

    /// Most recent finger location, so the hold timer can place the selection even if the
    /// finger produced no further events after touch-down.
    @State private var lastTouchLocation: CGPoint?

    /// Armed at touch-down; fires after `Config.inspectHoldDelay` and latches inspect if
    /// the touch is still down and stationary. A timer is required because `DragGesture`
    /// only reports *changes* — a perfectly still finger generates no events after
    /// touch-down, so the hold can never be detected from inside `onChanged` alone.
    @State private var inspectHoldTask: Task<Void, Never>?

    /// Timestamp of the current touch-down; inspect only engages after
    /// `Config.inspectHoldDelay` of resting, so starting a drag never triggers it.
    @State private var touchDownTime: Date?

    /// Drives post-flick deceleration; cancelled by any new touch or data-driven scroll.
    @State private var momentumTask: Task<Void, Never>?

    /// Auto-pans the chart while a scrubbing finger rests in the viewport's edge zones.
    @State private var edgePanTask: Task<Void, Never>?

    /// Measured plot rect of the COB/IOB pane (canvas y-coords) for overlay alignment.
    @State private var cobIobPlotFrame: CGRect = .zero

    /// "Workouts on the chart" (display only). The stored switch; safe mode is kept by the reader, which
    /// hands over nothing while add-ons are off.
    @AppStorage(BaysylAddOns.workoutMarkersKey) private var workoutMarkersOn = true
    /// "Sleep on chart" (display only): its stored switch and the stored "Share sleep and workouts" switch it
    /// needs. Safe mode is checked where the bands are worked out.
    @AppStorage(BaysylAddOns.sleepMarkersKey) private var sleepMarkersOn = true
    @AppStorage(HealthShareDefaultsStore.enabledKey) private var healthShareOn = false
    /// "Sensor changes on the chart" (display only). The stored switch; safe mode is kept by the Home model,
    /// which holds no session while add-ons are off.
    @AppStorage(BaysylAddOns.sensorMarkersKey) private var sensorMarkersOn = true
    /// "Maximum heart rate" (display only): what the user typed (0: Auto) and the last Auto value.
    @AppStorage(HeartZoneSettings.storedKey) private var storedMaxHeartRate = 0
    @AppStorage(HeartZoneSettings.autoValueKey) private var autoMaxHeartRate = 0
    /// The user's own zone boundaries ("" while the zones follow the maximum heart rate). Display only.
    @AppStorage(HeartZoneSettings.zonesKey) private var storedHeartZones = ""
    /// "Coffee button" (display only): the stored switch, and the count that goes up with every logged coffee.
    /// The tap times are read from the coffee ledger when the view appears and when that count changes.
    @AppStorage(BaysylAddOns.coffeeButtonKey) private var coffeeSwitchOn = true
    @AppStorage(BaysylCoffeeLog.serialKey) private var coffeeSerial = 0
    @State private var coffeeTaps: [Date] = MainChartView.loadCoffeeTaps()

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Sleep from Apple Health: the faintest layer, behind the workouts and BEHIND the canvas, so the
            // glucose dots are drawn over it. A few rectangles; the canvas is never re-laid for it.
            sleepBandsOverlay
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            // Workouts from Apple Health, shaded BEHIND the canvas so the glucose line is drawn over them.
            // Pure overlay like the pod markers: a few rectangles, the canvas is never re-laid for it.
            workoutBandsOverlay
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            // The CGM sensor's warm-up, shaded behind the canvas like the workouts.
            ZStack(alignment: .topLeading) { sensorWarmupOverlay }
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            MainChartCanvas(
                state: state,
                units: units,
                highGlucose: highGlucose,
                lowGlucose: lowGlucose,
                currentGlucoseTarget: currentGlucoseTarget,
                glucoseColorScheme: glucoseColorScheme,
                displayXgridLines: displayXgridLines,
                displayYgridLines: displayYgridLines,
                thresholdLines: thresholdLines,
                visibleSeconds: visibleSeconds,
                windowStart: renderWindowStart,
                windowEnd: renderWindowEnd,
                canvasWidth: canvasWidth,
                basalHeight: basalHeight,
                mainHeight: mainHeight,
                cobIobHeight: cobIobHeight,
                glucoseYDomain: paddedGlucoseYDomain
            )
            .equatable()
            .offset(x: -canvasOffsetX)
            .scaleEffect(x: pinchScale, y: 1, anchor: pinchScaleAnchor)

            if OffworldTheme.isEnabled, thresholdLines {
                ZStack(alignment: .topLeading) { offworldThresholdLines }
                    .frame(width: viewportWidth, height: basalHeight + mainHeight + cobIobHeight, alignment: .topLeading)
                    .allowsHitTesting(false)
            }

            // Pod change, 72 hours and hard stop, when their times are in view. Pure overlay: at most
            // three rules, positioned like the selection; the canvas is never re-laid for it.
            podMarkersOverlay
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            // Where the CGM sensor was changed and where its session ends, when those times are in view.
            // The same kind of overlay as the pod markers; its tags step under the pod tags.
            sensorMarkersOverlay
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            // One small chip per workout in view ("RUN 12 m"), under the pod tags' row when they would meet.
            workoutChipsOverlay
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            // One tiny cup per logged coffee in view, in its own lane along the bottom of the glucose pane.
            coffeeMarkersOverlay
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)
                .onChange(of: coffeeSerial) { _, _ in coffeeTaps = MainChartView.loadCoffeeTaps() }

            // While the scrubbed time is inside a sleep period: one chip with its length and times, above the
            // coffee lane and clear of the tags at the top.
            ZStack(alignment: .topLeading) { sleepChipOverlay }
                .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
                .allowsHitTesting(false)

            nowOffscreenGradient

            // Pinned y-axis labels over the glucose pane, ABOVE the scrolled-back gradient
            // so the labels are never dimmed by it. Pure overlay; never re-lays the canvas.
            // CRITICAL: the explicit viewport-width frame below is load-bearing. `.offset`
            // does not shrink the canvas's *layout* bounds, so this ZStack is canvas-width
            // (~9x the screen); an unconstrained sibling inherits that width and its
            // trailing-aligned content renders thousands of points off-screen — which is
            // exactly how three axis-overlay attempts rendered "nothing".
            VStack(spacing: 0) {
                Color.clear.frame(height: basalHeight)
                StaticYAxisChart(
                    yDomain: paddedGlucoseYDomain,
                    units: units,
                    displayYgridLines: displayYgridLines
                )
                .equatable()
                .frame(height: mainHeight)
                // Keep the axis labels off the screen edge.
                .padding(.trailing, 4)
                Color.clear.frame(height: cobIobHeight)
            }
            .frame(width: viewportWidth, height: stackHeight, alignment: .topLeading)
            .allowsHitTesting(false)

            selectionOverlay
                .allowsHitTesting(false)
        }
        .frame(
            width: viewportWidth,
            height: basalHeight + mainHeight + cobIobHeight,
            alignment: .topLeading
        )
        .clipped()
        .contentShape(Rectangle())
        .onPreferenceChange(CobIobPlotFrameKey.self) { cobIobPlotFrame = $0 }
        .simultaneousGesture(panAndInspectGesture)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(TapGesture(count: 2).onEnded { cycleZoomPreset() })
        .onDisappear {
            momentumTask?.cancel()
            inspectHoldTask?.cancel()
            edgePanTask?.cancel()
        }
        .onChange(of: scrollPosition) {
            updateRenderWindow()
        }
        .onChange(of: visibleSeconds) {
            updateRenderWindow(force: true)
        }
        .onChange(of: state.glucoseFromPersistence.last?.glucose) {
            // Display only: picks up a workout that ended while Home was open. Returns at once; the read
            // runs in its own low-priority task, at most every 5 minutes, and not before the launch finished.
            WorkoutMarkerService.poke()
            state.updateStartEndMarkers()
            scrollToTrailingEdge()
            updateRenderWindow()
        }
        .onChange(of: state.enactedAndNonEnactedDeterminations.first?.deliverAt) {
            scrollToTrailingEdge()
            updateRenderWindow()
        }
        .onChange(of: units) {
            // TODO: - Refactor this to only update the Y Axis Scale
            state.setupGlucoseArray()
        }
        .onAppear {
            if !mainChartHasInitialized {
                state.updateStartEndMarkers()
                scrollToTrailingEdge()
                updateRenderWindow(force: true)
                mainChartHasInitialized = true
            }
        }
        // The chart is a custom gesture canvas VoiceOver cannot explore; give it a
        // spoken summary. (A full AXChartDescriptor audio graph is a follow-up that
        // needs on-device VoiceOver verification to avoid misrepresenting trends.)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(chartAccessibilitySummary))
    }

    /// Spoken summary of the visible glucose: latest value and the min–max range.
    private var chartAccessibilitySummary: String {
        let visible = state.glucoseFromPersistence.filter { ($0.date ?? .distantPast) >= renderWindowStart }
        let sample = visible.isEmpty ? state.glucoseFromPersistence : visible
        guard let latest = sample.last else {
            return String(localized: "Glucose chart, no data", comment: "Accessibility: empty chart")
        }
        let unitLabel = units.spokenValue
        func format(_ value: Int16) -> String {
            units == .mgdL ? Decimal(value).description : Decimal(value).formattedAsMmolL
        }
        let latestString = format(latest.glucose)
        let values = sample.map(\.glucose)
        if let low = values.min(), let high = values.max(), low != high {
            return String(
                localized: "Glucose chart. Latest \(latestString) \(unitLabel). Visible range \(format(low)) to \(format(high)).",
                comment: "Accessibility: chart summary with range"
            )
        }
        return String(
            localized: "Glucose chart. Latest \(latestString) \(unitLabel).",
            comment: "Accessibility: chart summary"
        )
    }
}

// MARK: - Layout metrics

extension MainChartView {
    private var viewportWidth: CGFloat { max(geo.size.width, 1) }

    // Pane splits of the chart's own allocation, preserving the proportions
    // of the previous screen-height fractions (0.05 / 0.33 / 0.12 = 10% /
    // 66% / 24% of the 50% chart block).
    var basalHeight: CGFloat { chartHeight * 0.10 }
    var mainHeight: CGFloat { chartHeight * 0.66 }
    var cobIobHeight: CGFloat { chartHeight * 0.24 }

    private var windowSeconds: TimeInterval {
        max(renderWindowEnd.timeIntervalSince(renderWindowStart), 1)
    }

    /// Width of the pre-laid-out canvas covering the render window.
    private var canvasWidth: CGFloat {
        viewportWidth * CGFloat(windowSeconds / visibleSeconds)
    }

    /// Pixel offset of the canvas for the current leading-edge date. Derived,
    /// not stored: re-anchoring the window recomputes it consistently.
    private var canvasOffsetX: CGFloat {
        CGFloat(scrollPosition.timeIntervalSince(renderWindowStart) / windowSeconds) * canvasWidth
    }

    /// Re-anchors the render window when the visible window nears its edge.
    /// Between re-anchors, panning stays a pure offset transform.
    func updateRenderWindow(force: Bool = false) {
        let pad = MainChartHelper.Config.renderWindowPadFactor * visibleSeconds
        let margin = MainChartHelper.Config.renderWindowMarginFactor * visibleSeconds
        let domainStart = state.startMarker
        let domainEnd = max(state.endMarker, domainStart.addingTimeInterval(1))
        // Trailing overscan can push the visible window past the domain; the
        // window itself never exceeds the domain, so compare clamped edges.
        let visibleStart = max(scrollPosition, domainStart)
        let visibleEnd = min(scrollPosition.addingTimeInterval(visibleSeconds), domainEnd)

        let nearLeft = visibleStart.timeIntervalSince(renderWindowStart) < margin
            && renderWindowStart > domainStart
        let nearRight = renderWindowEnd.timeIntervalSince(visibleEnd) < margin
            && renderWindowEnd < domainEnd
        let uncovered = visibleStart < renderWindowStart || visibleEnd > renderWindowEnd
        guard force || nearLeft || nearRight || uncovered else { return }

        let newStart = max(visibleStart.addingTimeInterval(-pad), domainStart)
        let newEnd = min(visibleEnd.addingTimeInterval(pad), domainEnd)
        guard newStart != renderWindowStart || newEnd != renderWindowEnd else { return }
        renderWindowStart = newStart
        renderWindowEnd = newEnd
    }

    /// Glucose y-domain padded above and below so values at the data extremes (and the carb
    /// markers `CarbView` pins to the old baseline) render fully instead of straddling the
    /// plot edge. Also gives the plot visual breathing room at top and bottom.
    var paddedGlucoseYDomain: ClosedRange<Decimal> {
        let padding: Decimal = 25 // mg/dL
        let lower = state.minYAxisValue - padding
        let upper = state.maxYAxisValue + padding
        return units == .mgdL ? lower ... upper : lower.asMmolL ... upper.asMmolL
    }
}

// MARK: - Selection lookup (shell-owned; the canvas knows nothing about selection)

extension MainChartView {
    var selectedGlucose: GlucoseStored? {
        guard let selection = selection else { return nil }
        let range = selection.addingTimeInterval(-150) ... selection.addingTimeInterval(150)
        return state.glucoseFromPersistence.first { $0.date.map(range.contains) ?? false }
    }

    private func findDetermination(in range: ClosedRange<Date>) -> OrefDetermination? {
        let now = Date.now
        return state.enactedAndNonEnactedDeterminations.first {
            $0.deliverAt ?? now >= range.lowerBound && $0.deliverAt ?? now <= range.upperBound
        }
    }

    var selectedCOBValue: OrefDetermination? {
        guard let selection = selection else { return nil }
        let range = selection.addingTimeInterval(-150) ... selection.addingTimeInterval(150)
        return findDetermination(in: range)
    }

    var selectedIOBValue: OrefDetermination? {
        guard let selection = selection else { return nil }
        let range = selection.addingTimeInterval(-150) ... selection.addingTimeInterval(150)
        return findDetermination(in: range)
    }
}

// MARK: - Selection overlay (rendered in the shell, never re-lays the canvas)

extension MainChartView {
    private var stackHeight: CGFloat { basalHeight + mainHeight + cobIobHeight }

    private func xPosition(for date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(scrollPosition) / visibleSeconds) * viewportWidth
    }

    private func glucoseYPosition(for glucose: GlucoseStored) -> CGFloat {
        let value = units == .mgdL ? Decimal(glucose.glucose) : Decimal(glucose.glucose).asMmolL
        let domain = paddedGlucoseYDomain
        let span = domain.upperBound - domain.lowerBound
        let fraction = span == 0 ? 0.5 :
            Double(truncating: ((value - domain.lowerBound) / span) as NSDecimalNumber)
        return basalHeight + mainHeight * CGFloat(1 - min(max(fraction, 0), 1))
    }

    /// Off-world only: the high and low thresholds as thin glowing hairlines that fade toward both
    /// screen edges. Same values and the same y mapping as the selection dots; decoration-free of touches.
    @ViewBuilder var offworldThresholdLines: some View {
        let domain = paddedGlucoseYDomain
        let span = domain.upperBound - domain.lowerBound
        ForEach([highGlucose, lowGlucose], id: \.self) { threshold in
            let value = units == .mgdL ? threshold : threshold.asMmolL
            let fraction = span == 0 ? 0.5 : Double(truncating: ((value - domain.lowerBound) / span) as NSDecimalNumber)
            if fraction >= 0, fraction <= 1 {
                // amber for high and the stock low colour for low (static scheme); stock colours otherwise
                let color = OffworldTheme.homeGlucoseColor(
                    value: threshold,
                    low: lowGlucose,
                    high: highGlucose,
                    target: currentGlucoseTarget,
                    scheme: glucoseColorScheme,
                    inRange: .cyan
                )
                let fade = LinearGradient(
                    stops: [
                        .init(color: color.opacity(0), location: 0),
                        .init(color: color, location: 0.2),
                        .init(color: color, location: 0.8),
                        .init(color: color.opacity(0), location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                ZStack {
                    Rectangle().fill(fade).frame(height: 4).opacity(0.3).blur(radius: 2)
                    Rectangle().fill(fade).frame(height: 0.75)
                }
                .frame(width: viewportWidth, height: 8)
                .position(x: viewportWidth / 2, y: basalHeight + mainHeight * CGFloat(1 - fraction))
            }
        }
    }

    private func cobIobYPosition(forChartValue value: Double) -> CGFloat {
        let domain = MainChartHelper.cobIobYDomain(
            minCob: state.minValueCobChart,
            maxCob: state.maxValueCobChart,
            minIob: state.minValueIobChart,
            maxIob: state.maxValueIobChart
        )
        let span = domain.upperBound - domain.lowerBound
        let fraction = span == 0 ? 0.5 : (value - domain.lowerBound) / span
        // the pane's hour labels reserve space inside the pane frame, so the
        // plot is shorter than cobIobHeight; map through the measured plot rect
        let plotTop = cobIobPlotFrame == .zero ? basalHeight + mainHeight : cobIobPlotFrame.minY
        let plotHeight = cobIobPlotFrame == .zero ? cobIobHeight : cobIobPlotFrame.height
        return plotTop + plotHeight * CGFloat(1 - min(max(fraction, 0), 1))
    }

    /// Dark fade pinned to the trailing edge whenever "now" is scrolled off-screen.
    /// Without it, yesterday's 2 am and today's 2 am are visually indistinguishable; the
    /// fade signals "you are looking at the past — newer data lies this way". Opacity
    /// ramps in over the first 30 min of scroll-back so it doesn't pop at the boundary.
    @ViewBuilder private var nowOffscreenGradient: some View {
        let trailingEdge = scrollPosition.addingTimeInterval(visibleSeconds)
        let secondsBehindNow = Date.now.timeIntervalSince(trailingEdge)
        let color: Color = (colorScheme == .dark ? Color.bgDarkerDarkBlue : Color.black.opacity(0.25))
        if secondsBehindNow > 0 {
            let strength = min(1.0, secondsBehindNow / 1800)
            LinearGradient(
                colors: [color.opacity(0), color.opacity(0.8 * strength)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 120, height: stackHeight)
            .frame(width: viewportWidth, alignment: .trailing)
            .allowsHitTesting(false)
        }
    }

    /// Vertical indicator + point highlights for the selection, positioned with the same
    /// linear maps the canvas uses. The readout itself is Home's (`ChartSelectionRow`).
    @ViewBuilder private var selectionOverlay: some View {
        if let selectedGlucose, let selectionDate = selectedGlucose.date {
            let x = xPosition(for: selectionDate)
            if x >= 0, x <= viewportWidth {
                let markColor = selectionMarkColor(
                    for: selectedGlucose,
                    highGlucose: highGlucose,
                    lowGlucose: lowGlucose,
                    currentGlucoseTarget: currentGlucoseTarget,
                    glucoseColorScheme: glucoseColorScheme
                )
                let glucoseY = glucoseYPosition(for: selectedGlucose)

                // Vertical indicator through all three panes.
                // Off-world: thin silver rule, silver ring with a cyan core. Same sizes and positions.
                Rectangle()
                    .fill(OffworldTheme.resolve(Color.tabBar, themed: .silver))
                    .frame(width: OffworldTheme.isEnabled ? 1 : 2, height: stackHeight)
                    .position(x: x, y: stackHeight / 2)

                // Selected glucose highlight.
                Circle().fill(OffworldTheme.resolve(markColor, themed: .silver))
                    .frame(width: 15, height: 15)
                    .position(x: x, y: glucoseY)
                Circle().fill(OffworldTheme.resolve(Color.primary, themed: .cyan))
                    .frame(width: OffworldTheme.isEnabled ? 9 : 6, height: OffworldTheme.isEnabled ? 9 : 6)
                    .position(x: x, y: glucoseY)

                // Selected COB / (scaled) IOB dots on the bottom pane, at the
                // determination's own timestamp: the lookup picks the newest
                // determination within ±150 s of the scrub point, so drawing its
                // value at the rule's x floats the dot off the stepped line.
                if let selectedCOBValue {
                    let dotX = xPosition(for: selectedCOBValue.deliverAt ?? selectionDate)
                    let y = cobIobYPosition(forChartValue: Double(selectedCOBValue.cob))
                    Circle().fill(Color.orange.opacity(0.8))
                        .frame(width: 15, height: 15)
                        .position(x: dotX, y: y)
                    Circle().fill(Color.primary)
                        .frame(width: 6, height: 6)
                        .position(x: dotX, y: y)
                }
                if let selectedIOBValue {
                    let dotX = xPosition(for: selectedIOBValue.deliverAt ?? selectionDate)
                    let scaled = MainChartHelper.scaledIobAmount(selectedIOBValue.iob?.doubleValue ?? 0)
                    let y = cobIobYPosition(forChartValue: scaled)
                    Circle().fill(Color.darkerBlue.opacity(0.8))
                        .frame(width: 15, height: 15)
                        .position(x: dotX, y: y)
                    Circle().fill(Color.primary)
                        .frame(width: 6, height: 6)
                        .position(x: dotX, y: y)
                }
            }
        }
    }
}

// MARK: - Zoom / pan / inspect gesture handling

extension MainChartView {
    private var isPinching: Bool { pinchAnchor != nil }

    /// Converts a horizontal translation (pt) into a time delta within the visible window.
    private func timeDelta(forTranslation dx: CGFloat) -> TimeInterval {
        TimeInterval(dx / viewportWidth) * visibleSeconds
    }

    /// The date under a given x position (in the viewport's coordinate space).
    private func date(atViewportX x: CGFloat) -> Date {
        let fraction = min(max(x / viewportWidth, 0), 1)
        return scrollPosition.addingTimeInterval(visibleSeconds * TimeInterval(fraction))
    }

    /// Keeps domain-edge content clear of the pinned y-axis labels.
    private var trailingOverscan: TimeInterval { visibleSeconds * 0.05 }

    /// Double-tap cycles the zoom presets, trailing edge anchored.
    private func cycleZoomPreset() {
        let presets = MainChartHelper.Config.zoomPresets
        let next = presets.first(where: { $0 > visibleSeconds + 1 }) ?? presets[0]
        let trailing = scrollPosition.addingTimeInterval(visibleSeconds)
        momentumTask?.cancel()
        // Snap, like pinch commits: animating the zoom animates canvasWidth,
        // which re-lays the canvas every animation frame.
        visibleSeconds = next
        scrollPosition = clampedLeadingEdge(trailing.addingTimeInterval(-next))
        updateRenderWindow(force: true)
    }

    /// Clamps a proposed leading edge so the visible window never leaves the chart's domain.
    private func clampedLeadingEdge(_ proposed: Date) -> Date {
        let earliest = state.startMarker
        let latest = state.endMarker.addingTimeInterval(trailingOverscan - visibleSeconds)
        return min(max(proposed, earliest), max(earliest, latest))
    }

    /// Anchors the visible window so the current reading stays on-screen at any zoom.
    private func scrollToTrailingEdge() {
        // Never yank the chart out from under an active gesture (pan, pinch, or an
        // in-progress inspect/scrub); the next data tick after the gesture ends will
        // re-anchor to trailing as before.
        guard !isPinching, panBaseline == nil, !isInspectLatched else { return }
        momentumTask?.cancel()
        // Wide zoom keeps the forecast-anchored framing; tighter zoom (where anchoring to
        // endMarker pushed `now` off the left) re-anchors to `now` plus a proportional peek.
        let forecastAnchoredTrailing = state.endMarker.addingTimeInterval(trailingOverscan)
        let nowAnchoredTrailing = Date.now
            .addingTimeInterval(visibleSeconds * MainChartHelper.Config.followForecastPeekFraction)
        let trailingEdge = min(forecastAnchoredTrailing, nowAnchoredTrailing)
        scrollPosition = clampedLeadingEdge(trailingEdge.addingTimeInterval(-visibleSeconds))
    }

    /// One-finger gesture: movement pans (with momentum on release); a press held in
    /// place for `Config.inspectHoldDelay` latches into inspect, after which dragging
    /// scrubs the selection until the finger lifts. Selection is rendered by a shell
    /// overlay and panning only mutates `scrollPosition` (a transform), so neither path
    /// ever re-lays the canvas.
    private var panAndInspectGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                momentumTask?.cancel()
                guard !isPinching else {
                    inspectHoldTask?.cancel()
                    edgePanTask?.cancel()
                    if selection != nil { selection = nil }
                    panBaseline = nil
                    touchDownTime = nil
                    isInspectLatched = false
                    return
                }
                lastTouchLocation = value.location
                if touchDownTime == nil {
                    touchDownTime = value.time
                    scheduleInspectHold()
                }

                // Once inspect has engaged, the rest of this touch scrubs the selection —
                // selection is rendered by a shell overlay, so scrubbing never re-lays
                // the canvas and stays gesture-rate smooth.
                if isInspectLatched {
                    updateSelection(atViewportX: value.location.x)
                    manageEdgePan(atViewportX: value.location.x)
                    return
                }

                let distance = hypot(value.translation.width, value.translation.height)
                if panBaseline == nil, distance < MainChartHelper.Config.inspectMovementTolerance {
                    // Finger is stationary: nothing to do here — the hold timer armed at
                    // touch-down will latch inspect if it stays that way.
                } else {
                    // Finger is travelling: pan. The touch can no longer become an inspect.
                    inspectHoldTask?.cancel()
                    if selection != nil { selection = nil }
                    if panBaseline == nil {
                        // Compensate for the distance already travelled inside the
                        // tolerance so the pan engages without a positional jump.
                        panBaseline = scrollPosition
                            .addingTimeInterval(timeDelta(forTranslation: value.translation.width))
                    }
                    if let baseline = panBaseline {
                        scrollPosition = clampedLeadingEdge(
                            baseline.addingTimeInterval(-timeDelta(forTranslation: value.translation.width))
                        )
                    }
                }
            }
            .onEnded { value in
                inspectHoldTask?.cancel()
                edgePanTask?.cancel()
                if selection != nil { selection = nil }
                touchDownTime = nil
                isInspectLatched = false
                lastTouchLocation = nil
                let wasPanning = panBaseline != nil
                panBaseline = nil
                guard wasPanning, !isPinching else { return }
                // Momentum: initial velocity in seconds of chart time per second.
                let velocity = -timeDelta(forTranslation: value.velocity.width)
                startMomentum(velocitySecondsPerSecond: velocity)
            }
    }

    /// Arms the inspect hold: after `Config.inspectHoldDelay`, if the touch is still down
    /// and has neither become a pan nor a pinch, latch into inspect mode at the finger's
    /// last known position — with a haptic tick so the mode change is felt.
    private func scheduleInspectHold() {
        inspectHoldTask?.cancel()
        inspectHoldTask = Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: UInt64(MainChartHelper.Config.inspectHoldDelay * 1_000_000_000)
            )
            guard !Task.isCancelled,
                  touchDownTime != nil, // finger still down
                  panBaseline == nil, // touch has not become a pan
                  !isPinching,
                  !isInspectLatched
            else { return }

            isInspectLatched = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            scrubPointHaptic.prepare()
            if let location = lastTouchLocation {
                updateSelection(atViewportX: location.x, withPointHaptic: false)
            }
        }
    }

    /// Snaps a viewport x to the 5-minute glucose cadence and updates the selection, skipping
    /// no-op writes: against the +/-150 s lookup window the 300 s snap lands on exactly one
    /// reading, so jitter yields a new value only when crossing to another one.
    private func updateSelection(atViewportX x: CGFloat, withPointHaptic: Bool = true) {
        let raw = date(atViewportX: x)
        let quantum: TimeInterval = 300
        let snapped = Date(
            timeIntervalSince1970: (raw.timeIntervalSince1970 / quantum).rounded() * quantum
        )
        guard selection != snapped else { return }
        selection = snapped
        // A featherlight tick whenever the scrub lands on an actual glucose reading.
        if withPointHaptic, hasGlucoseReading(near: snapped) {
            scrubPointHaptic.selectionChanged()
            scrubPointHaptic.prepare()
        }
    }

    /// Whether a glucose reading exists within the selection matching window of `date`.
    private func hasGlucoseReading(near date: Date) -> Bool {
        let range = date.addingTimeInterval(-150) ... date.addingTimeInterval(150)
        return state.glucoseFromPersistence.contains { $0.date.map(range.contains) ?? false }
    }

    /// While scrubbing, a finger resting in the viewport's edge zones auto-pans the chart
    /// so the scrub can continue into off-screen data. Speed scales with edge depth; only
    /// `scrollPosition` (a transform) and the overlay selection are mutated, so this runs
    /// at frame rate without touching the canvas.
    private func manageEdgePan(atViewportX x: CGFloat) {
        let zone = MainChartHelper.Config.edgePanZoneWidth
        let inZone = x < zone || x > viewportWidth - zone
        guard inZone else {
            edgePanTask?.cancel()
            edgePanTask = nil
            return
        }
        guard edgePanTask == nil else { return }
        edgePanTask = Task { @MainActor in
            let frameDuration: TimeInterval = 1.0 / 60.0
            while !Task.isCancelled, isInspectLatched {
                guard let fingerX = lastTouchLocation?.x else { break }
                let leftDepth = max(0, zone - fingerX) / zone
                let rightDepth = max(0, fingerX - (viewportWidth - zone)) / zone
                let depth = max(leftDepth, rightDepth)
                guard depth > 0 else { break }

                let direction: TimeInterval = rightDepth > 0 ? 1 : -1
                let speed = TimeInterval(depth) * visibleSeconds * 0.5 // chart-seconds per second
                let next = clampedLeadingEdge(
                    scrollPosition.addingTimeInterval(direction * speed * frameDuration)
                )
                guard next != scrollPosition else { break } // domain edge reached
                scrollPosition = next
                updateSelection(atViewportX: fingerX)

                try? await Task.sleep(nanoseconds: UInt64(frameDuration * 1_000_000_000))
            }
            edgePanTask = nil
        }
    }

    /// Deceleration after a flick. Mutates only `scrollPosition` (a transform), so each
    /// frame costs a GPU translation — the same cost profile as live panning.
    private func startMomentum(velocitySecondsPerSecond initialVelocity: TimeInterval) {
        // Ignore tiny flicks.
        guard abs(initialVelocity) > visibleSeconds * 0.05 else { return }
        momentumTask?.cancel()
        momentumTask = Task { @MainActor in
            var velocity = initialVelocity
            let frameDuration: TimeInterval = 1.0 / 60.0
            let decayPerFrame = 0.97
            while !Task.isCancelled, abs(velocity) > visibleSeconds * 0.02 {
                try? await Task.sleep(nanoseconds: UInt64(frameDuration * 1_000_000_000))
                guard !Task.isCancelled else { return }
                let next = clampedLeadingEdge(scrollPosition.addingTimeInterval(velocity * frameDuration))
                guard next != scrollPosition else { return } // hit a domain edge
                scrollPosition = next
                velocity *= decayPerFrame
            }
        }
    }

    /// Two-finger pinch drives the zoom level continuously, anchored under the pinch
    /// centroid. Zoom changes re-lay the canvas, so commits are quantized to a geometric
    /// grid (`Config.zoomStepRatio`) to bound the number of re-layouts per pinch.
    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                momentumTask?.cancel()
                if pinchAnchor == nil {
                    let fraction = min(max(value.startAnchor.x, 0), 1)
                    pinchAnchor = (
                        visibleAtStart: visibleSeconds,
                        anchorDate: scrollPosition.addingTimeInterval(visibleSeconds * fraction),
                        anchorFraction: fraction
                    )
                }
                guard let pinch = pinchAnchor, value.magnification > 0 else { return }

                // Live pinch previews as a transform: stretch the already-
                // laid-out canvas about the centroid. Pinch out
                // (magnification > 1) narrows the visible window, i.e. zooms
                // in. Once the stretch drifts past the commit threshold, a
                // crisp re-layout is committed mid-gesture and the transform
                // continues from that new baseline.
                let proposed = min(
                    max(pinch.visibleAtStart / TimeInterval(value.magnification), MainChartHelper.Config.minVisibleSeconds),
                    MainChartHelper.Config.maxVisibleSeconds
                )
                pinchScale = CGFloat(visibleSeconds / proposed)

                let drift = MainChartHelper.Config.pinchCommitScaleDrift
                if pinchScale > drift || pinchScale < 1 / drift {
                    commitPinchZoom(proposed)
                }
            }
            .onEnded { _ in
                guard pinchAnchor != nil else { return }
                commitPinchZoom(visibleSeconds / TimeInterval(pinchScale))
                // The commit no-ops when the zoom quantizes back to the
                // current value; the preview must still un-stretch.
                pinchScale = 1
                pinchAnchor = nil
            }
    }

    /// Quantizes to the geometric zoom grid and re-lays the canvas exactly
    /// once: window re-anchor happens in the same transaction, else the
    /// commit first lays out the OLD window at the new zoom (a canvas up to
    /// 12x the viewport) before re-laying at the right size.
    private func commitPinchZoom(_ proposed: TimeInterval) {
        guard let pinch = pinchAnchor else { return }
        let ratio = MainChartHelper.Config.zoomStepRatio
        let step = (log(proposed / MainChartHelper.Config.defaultVisibleSeconds) / log(ratio)).rounded()
        var quantized = MainChartHelper.Config.defaultVisibleSeconds * pow(ratio, step)
        quantized = min(
            max(quantized, MainChartHelper.Config.minVisibleSeconds),
            MainChartHelper.Config.maxVisibleSeconds
        )
        // A no-op commit would just snap the preview back to 1 with no fresh
        // layout to justify it.
        guard quantized != visibleSeconds else { return }

        visibleSeconds = quantized
        scrollPosition = clampedLeadingEdge(
            pinch.anchorDate.addingTimeInterval(-quantized * pinch.anchorFraction)
        )
        updateRenderWindow(force: true)
        pinchScale = 1
    }

    /// Anchor for the live-pinch stretch: the centroid's layout position on
    /// the canvas, so the content under the fingers stays put on screen.
    private var pinchScaleAnchor: UnitPoint {
        guard let pinch = pinchAnchor, canvasWidth > 0 else { return .center }
        // The scale composes on top of the already-offset render, anchored in
        // the canvas's layout frame (origin at viewport 0) — so the centroid's
        // viewport position is the anchor and the content under the fingers
        // stays put on screen.
        return UnitPoint(x: pinch.anchorFraction * viewportWidth / canvasWidth, y: 0.5)
    }
}

// MARK: - Pinned y-axis overlay

/// Chart that renders only the glucose y-axis — the original `mainChartYAxis` content,
/// verbatim — at a fixed position over the scrolling canvas. This is the successor of the
/// old "dummy chart" overlay. It rendered "nothing" during this refactor only because its
/// container inherited the canvas's layout width and drew the trailing labels thousands of
/// points off-screen; with the container pinned to the viewport (see the load-bearing frame
/// at the call site), the pattern works as it always did.
struct StaticYAxisChart: View {
    let yDomain: ClosedRange<Decimal>
    let units: GlucoseUnits
    let displayYgridLines: Bool

    var body: some View {
        Chart {
            // Invisible content at the domain corners so both scales are resolvable and
            // the plot (and with it the axis) materializes.
            PointMark(x: .value("Edge", 0.0), y: .value("Min", yDomain.lowerBound))
                .opacity(0)
            PointMark(x: .value("Edge", 1.0), y: .value("Max", yDomain.upperBound))
                .opacity(0)
        }
        .chartXScale(domain: 0.0 ... 1.0)
        .chartYScale(domain: yDomain)
        .chartXAxis(.hidden)
        .chartYAxis { mainChartYAxis }
        .chartLegend(.hidden)
    }

    private var mainChartYAxis: some AxisContent {
        AxisMarks(position: .trailing) { value in
            if displayYgridLines, OffworldTheme.isEnabled {
                AxisGridLine(stroke: .init(lineWidth: 0.5))
                    .foregroundStyle(OffworldTheme.Swatch.cyan.color.opacity(0.055))
            } else if displayYgridLines {
                AxisGridLine(stroke: .init(lineWidth: 0.5, dash: [2, 3]))
            } else {
                AxisGridLine(stroke: .init(lineWidth: 0, dash: [2, 3]))
            }
            if let glucoseValue = value.as(Double.self), glucoseValue > 0 {
                /// fix offset between the two charts...
                if units == .mmolL {
                    AxisTick(length: 7, stroke: .init(lineWidth: 7)).foregroundStyle(Color.clear)
                }
                AxisValueLabel()
                    .font(OffworldTheme.axisLabelFont(stock: .footnote))
                    .foregroundStyle(OffworldTheme.isEnabled ? OffworldTheme.Swatch.chrome.color.opacity(0.7) : Color.primary)
            }
        }
    }
}

// MARK: - Canvas (laid out once per data / zoom change; translated while panning)

struct MainChartCanvas: View {
    var state: Home.StateModel
    var units: GlucoseUnits
    var highGlucose: Decimal
    var lowGlucose: Decimal
    var currentGlucoseTarget: Decimal
    var glucoseColorScheme: GlucoseColorScheme
    var displayXgridLines: Bool
    var displayYgridLines: Bool
    var thresholdLines: Bool
    var visibleSeconds: TimeInterval
    /// Rendered slice of the domain; all panes share this x-scale.
    var windowStart: Date
    var windowEnd: Date
    var canvasWidth: CGFloat
    var basalHeight: CGFloat
    var mainHeight: CGFloat
    var cobIobHeight: CGFloat
    var glucoseYDomain: ClosedRange<Decimal>

    @State var basalProfiles: [BasalProfile] = []
    @State var preparedTempBasals: [(start: Date, end: Date, rate: Double, isScheduled: Bool)] = []

    // Computed (not stored) on purpose: stored properties participate in SwiftUI's
    // change detection, and a stored reference initialized per-init could mark this view
    // as "changed" on every parent body evaluation — i.e. on every pan frame — defeating
    // the body skip this whole architecture depends on.
    var context: NSManagedObjectContext { CoreDataStack.shared.persistentContainer.viewContext }

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.calendar) var calendar

    var upperLimit: Decimal {
        units == .mgdL ? 400 : 22.2
    }

    // The point series sliced to the render window: marks outside the window
    // clip invisibly but still cost layout, so with 72h loaded an unfiltered
    // re-layout (every pinch step) does 3x the work for nothing.
    var windowedGlucose: [GlucoseStored] {
        state.glucoseFromPersistence.filter { entry in
            guard let date = entry.date else { return false }
            return date >= windowStart && date <= windowEnd
        }
    }

    var windowedInsulin: [PumpEventStored] {
        state.insulinFromPersistence.filter { entry in
            guard let date = entry.timestamp else { return false }
            return date >= windowStart && date <= windowEnd
        }
    }

    var windowedCarbs: [CarbEntryStored] {
        state.carbsFromPersistence.filter { entry in
            guard let date = entry.date else { return false }
            return date >= windowStart && date <= windowEnd
        }
    }

    var windowedFPUs: [CarbEntryStored] {
        state.fpusFromPersistence.filter { entry in
            guard let date = entry.date else { return false }
            return date >= windowStart && date <= windowEnd
        }
    }

    var windowedDeterminations: [OrefDetermination] {
        state.enactedAndNonEnactedDeterminations.filter { entry in
            guard let date = entry.deliverAt else { return false }
            return date >= windowStart && date <= windowEnd
        }
    }

    /// Coordinate space for plot-frame preferences; pane-local plot rects let the
    /// shell's selection overlay match the charts' real plot areas.
    static let coordinateSpaceName = "mainChartCanvas"

    var body: some View {
        VStack(spacing: 0) {
            basalChart
            mainChart
            cobIobChart
        }
        .frame(width: canvasWidth)
        .coordinateSpace(name: Self.coordinateSpaceName)
        .onAppear {
            calculateTempBasals()
            // without pump history nothing else fills the profile line
            calculateBasals()
        }
    }
}

/// Plot-area rect of the COB/IOB pane in canvas coordinates (y is offset-independent).
struct CobIobPlotFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

// MARK: - Main (glucose) chart pane

extension MainChartCanvas {
    var mainChart: some View {
        // slice each series once per layout; these were computed properties
        // re-evaluated on every reference (glucose alone was scanned 3x)
        let glucose = windowedGlucose
        let insulin = windowedInsulin
        let carbs = windowedCarbs
        let fpus = windowedFPUs

        return Chart {
            drawCurrentTimeMarker()
            drawThresholdLines()

            GlucoseTargetsView(
                targetProfiles: state.targetProfiles
            )

            OverrideView(
                state: state,
                overrides: state.overrides,
                overrideRunStored: state.overrideRunStored,
                units: state.units,
                viewContext: context
            )

            TempTargetView(
                tempTargetStored: state.tempTargetStored,
                tempTargetRunStored: state.tempTargetRunStored,
                units: state.units,
                viewContext: context
            )

            InsulinView(
                glucoseData: glucose,
                insulinData: insulin,
                units: state.units,
                bolusDisplayThreshold: state.bolusDisplayThreshold
            )

            CarbView(
                glucoseData: glucose,
                units: state.units,
                carbData: carbs,
                fpuData: fpus,
                minValue: units == .mgdL ? state.minYAxisValue : state.minYAxisValue
                    .asMmolL
            )

            ForecastView(
                preprocessedData: state.preprocessedData,
                minForecast: state.minForecast,
                maxForecast: state.maxForecast,
                units: state.units,
                maxValue: state.maxYAxisValue,
                forecastDisplayType: state.forecastDisplayType,
                lastDeterminationDate: state.determinationsFromPersistence.first?.deliverAt ?? .distantPast
            )

            GlucoseChartView(
                glucoseData: glucose,
                units: state.units,
                highGlucose: state.highGlucose,
                lowGlucose: state.lowGlucose,
                currentGlucoseTarget: state.currentGlucoseTarget,
                isSmoothingEnabled: state.isSmoothingEnabled,
                glucoseColorScheme: state.glucoseColorScheme
            )
        }
        .frame(width: canvasWidth, height: mainHeight)
        .chartXScale(domain: windowStart ... windowEnd)
        .chartXAxis { mainChartXAxis }
        .chartYAxis(.hidden)
        .chartYScale(domain: glucoseYDomain)
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            // Off-world only: the newest reading's dot, label and pulse live outside the chart marks.
            if OffworldTheme.isEnabled,
               let newest = glucose.filter({ !$0.isManual }).max(by: { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }),
               let date = newest.date, Date().timeIntervalSince(date) < 15 * 60,
               let plotFrame = proxy.plotFrame
            {
                GeometryReader { geo in
                    let frame = geo[plotFrame]
                    let value = state.units == .mgdL ? Decimal(newest.glucose) : Decimal(newest.glucose).asMmolL
                    if let point = proxy.position(for: (date, value)) {
                        OffworldNewestReading(
                            position: CGPoint(x: frame.minX + point.x, y: frame.minY + point.y),
                            plotWidth: frame.maxX,
                            color: OffworldTheme.homeGlucoseColor(
                                value: Decimal(newest.glucose),
                                low: state.lowGlucose,
                                high: state.highGlucose,
                                target: state.currentGlucoseTarget,
                                scheme: state.glucoseColorScheme,
                                inRange: .cyan
                            ),
                            label: state.units == .mgdL ? "\(newest.glucose)" : Decimal(newest.glucose).formattedAsMmolL,
                            showsAccentRing: OffworldTheme.band(
                                value: Decimal(newest.glucose),
                                low: state.lowGlucose,
                                high: state.highGlucose
                            ) == .inRange
                        )
                    }
                }
                // Decoration only: never takes a touch, so press-and-hold inspection, panning and zoom are untouched.
                .allowsHitTesting(false)
            }
        }
        .chartForegroundStyleScale([
            "iob": Color.insulin,
            "uam": Color.uam,
            "zt": Color.zt,
            "cob": Color.orange
        ])
    }
}

// MARK: - Change detection

/// Explicit equality so SwiftUI provably skips the canvas body during panning/momentum
/// (which only change the shell's offset). Data updates still propagate: they arrive via
/// Observation tracking of `state`, which invalidates the body independently of this check.
extension MainChartCanvas: Equatable {
    static func == (lhs: MainChartCanvas, rhs: MainChartCanvas) -> Bool {
        lhs.state === rhs.state &&
            lhs.units == rhs.units &&
            lhs.highGlucose == rhs.highGlucose &&
            lhs.lowGlucose == rhs.lowGlucose &&
            lhs.currentGlucoseTarget == rhs.currentGlucoseTarget &&
            lhs.glucoseColorScheme == rhs.glucoseColorScheme &&
            lhs.displayXgridLines == rhs.displayXgridLines &&
            lhs.displayYgridLines == rhs.displayYgridLines &&
            lhs.thresholdLines == rhs.thresholdLines &&
            lhs.visibleSeconds == rhs.visibleSeconds &&
            lhs.windowStart == rhs.windowStart &&
            lhs.windowEnd == rhs.windowEnd &&
            lhs.canvasWidth == rhs.canvasWidth &&
            lhs.basalHeight == rhs.basalHeight &&
            lhs.mainHeight == rhs.mainHeight &&
            lhs.cobIobHeight == rhs.cobIobHeight &&
            lhs.glucoseYDomain == rhs.glucoseYDomain
    }
}

extension StaticYAxisChart: Equatable {}

// MARK: - Pod markers (display only)

extension Home.StateModel {
    /// The 72-hour mark of the Omnipod on the body, or nil for any other pump and when there is no pod.
    /// The same value the Home header already shows; read only.
    var podExpiryForChart: Date? {
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylPodExpires 90` pretends a pod reaches 72 hours in 90 minutes.
            if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-BaysylPodExpires"),
               index + 1 < ProcessInfo.processInfo.arguments.count,
               let minutes = Double(ProcessInfo.processInfo.arguments[index + 1])
            {
                return Self.debugLaunch.addingTimeInterval(minutes * 60)
            }
        #endif
        // The expiry is only ever set after the model is wired up, so checking it first keeps this safe
        // to read from a view that draws before then (`provider` and its services are nil until that point).
        guard let expires = pumpExpiresAtDate,
              let provider = provider as Home.Provider?,
              let deviceManager = provider.deviceManager as DeviceDataManager?,
              deviceManager.pumpManager is OmniPumpManager
        else { return nil }
        return expires
    }

    #if DEBUG && targetEnvironment(simulator)
        private static let debugLaunch = Date()
    #endif
}

extension MainChartView {
    /// A dashed rule down the glucose pane with a small tag at its top, one per pod time in view.
    /// Off-world: brass, amber or red with a cut-corner tag. Stock: a quiet grey rule and caption.
    @ViewBuilder private var podMarkersOverlay: some View {
        let markers = PodTimeline.markers(
            expiresAt: state.podExpiryForChart,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds)
        )
        let themed = OffworldTheme.isEnabled
        ZStack(alignment: .topLeading) {
            ForEach(Array(markers.enumerated()), id: \.offset) { _, marker in
                let x = CGFloat(marker.fraction) * viewportWidth
                let tint: Color = themed ? OffworldLive.podColor(marker.kind) : Color.secondary
                Path { path in
                    path.move(to: CGPoint(x: x, y: basalHeight))
                    path.addLine(to: CGPoint(x: x, y: basalHeight + mainHeight))
                }
                .stroke(tint.opacity(themed ? 0.9 : 0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                Group {
                    if themed {
                        Text(verbatim: marker.kind.label)
                            .font(.system(size: 9, weight: .bold).width(.expanded))
                            .foregroundStyle(OffworldLive.background)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(OffworldLiveCutShape(cut: 4).fill(tint))
                    } else {
                        Text(verbatim: marker.kind.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(.systemBackground).opacity(0.75)))
                    }
                }
                .fixedSize()
                // Kept inside the viewport: the tag sits to the left of a rule near the right edge.
                .position(
                    x: min(max(x + (x > viewportWidth - 110 ? -48 : 48), 50), viewportWidth - 50),
                    y: basalHeight + 12
                )
            }
        }
    }
}

// MARK: - Sensor markers (display only)

extension Home.StateModel {
    /// The CGM sensor session for the chart, or nil (switch off, safe mode, a CGM that reports no start).
    var sensorSessionForChart: SensorTimeline.Session? {
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylSensorStarted 150` pretends a sensor was started 150 minutes ago.
            if let text = BaysylDebug.value(after: "-BaysylSensorStarted"), let minutes = Double(text),
               BaysylAddOns.sensorMarkers
            {
                let start = Self.debugLaunch.addingTimeInterval(-minutes * 60)
                return SensorTimeline.Session(
                    start: start,
                    ends: start.addingTimeInterval(10.5 * 24 * 3600),
                    warmupEnds: start.addingTimeInterval(25 * 60)
                )
            }
        #endif
        return cgmSensorSession
    }

    /// The CGM sensor session for the "Sensor life" readout, or nil (switch off, safe mode, no session).
    var sensorSessionForLife: SensorTimeline.Session? {
        guard BaysylAddOns.sensorLife else { return nil }
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylSensorLeft 37` pretends a G7 with 37 hours to its 10-day expiry (and 12
            // more of grace). A negative number is past the expiry: -3 is 3 hours into the grace period,
            // -13 is an hour after the end.
            if let text = BaysylDebug.value(after: "-BaysylSensorLeft"), let hours = Double(text) {
                let expiry = Self.debugLaunch.addingTimeInterval(hours * 3600 + 20 * 60)
                return SensorTimeline.Session(
                    start: expiry.addingTimeInterval(-10 * 24 * 3600),
                    ends: expiry.addingTimeInterval(12 * 3600),
                    graceBegins: expiry
                )
            }
        #endif
        return cgmSensorSession
    }
}

extension MainChartView {
    private var sensorSession: SensorTimeline.Session? {
        sensorMarkersOn ? state.sensorSessionForChart : nil
    }

    /// Off-world: silver for the change, sunset for the end (the pod uses gold, amber and red; workouts mint).
    private func sensorTint(_ kind: SensorTimeline.Kind) -> Color {
        guard OffworldTheme.isEnabled else { return Color.secondary }
        return kind == .changed ? OffworldLive.silver : OffworldLive.sunset
    }

    /// Estimated tag width (glyph and the longer label), only used to keep tags apart and inside the chart.
    private var sensorTagWidth: Double { OffworldTheme.isEnabled ? 136 : 122 }

    /// Where the pod tags sit on the top row (beside their rules), as the pod overlay draws them.
    private var podTagRanges: [ClosedRange<Double>] {
        PodTimeline.markers(
            expiresAt: state.podExpiryForChart,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds)
        ).map { marker -> ClosedRange<Double> in
            let x = Double(marker.fraction) * Double(viewportWidth)
            let center = min(max(x + (x > Double(viewportWidth) - 110 ? -48 : 48), 50), Double(viewportWidth) - 50)
            return (center - 56) ... (center + 56)
        }
    }

    private var sensorMarkers: [SensorTimeline.Marker] {
        SensorTimeline.markers(
            session: sensorSession,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds)
        )
    }

    /// One place per sensor marker, stepping under the pod tags when they would meet.
    private func sensorTagPlaces(_ markers: [SensorTimeline.Marker]) -> [SensorTimeline.TagPlace] {
        SensorTimeline.tagPlaces(
            markers: markers,
            width: sensorTagWidth,
            chartWidth: Double(viewportWidth),
            blockedTopRow: podTagRanges
        )
    }

    /// The rows the sensor tags take, for the workout chips placed after them.
    private var sensorTagRows: [[ClosedRange<Double>]] {
        let markers = sensorMarkers
        guard !markers.isEmpty else { return [] }
        return SensorTimeline.takenRows(sensorTagPlaces(markers), width: sensorTagWidth)
    }

    /// A faint shade over the sensor's warm-up, behind the canvas.
    @ViewBuilder private var sensorWarmupOverlay: some View {
        if let range = SensorTimeline.warmup(
            session: sensorSession,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds)
        ) {
            let x0 = CGFloat(range.lowerBound) * viewportWidth
            let width = max(CGFloat(range.upperBound - range.lowerBound) * viewportWidth, 1)
            Rectangle()
                .fill(sensorTint(.changed).opacity(OffworldTheme.isEnabled ? 0.10 : 0.08))
                .frame(width: width, height: mainHeight)
                .position(x: x0 + width / 2, y: basalHeight + mainHeight / 2)
        }
    }

    /// A dashed rule down the glucose pane with a tag at its top where the sensor was changed and where its
    /// session ends, like the pod markers. Off-world: silver or sunset cut-corner tag with a sensor glyph.
    /// Stock: the same quiet grey rule and caption as the pod, with the glyph.
    @ViewBuilder private var sensorMarkersOverlay: some View {
        let markers = sensorMarkers
        if !markers.isEmpty {
            let themed = OffworldTheme.isEnabled
            let places = sensorTagPlaces(markers)
            ZStack(alignment: .topLeading) {
                ForEach(Array(markers.enumerated()), id: \.offset) { index, marker in
                    let x = CGFloat(marker.fraction) * viewportWidth
                    let tint = sensorTint(marker.kind)
                    Path { path in
                        path.move(to: CGPoint(x: x, y: basalHeight))
                        path.addLine(to: CGPoint(x: x, y: basalHeight + mainHeight))
                    }
                    .stroke(tint.opacity(themed ? 0.9 : 0.7), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))

                    Group {
                        if themed {
                            HStack(spacing: 3) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.system(size: 9, weight: .bold))
                                Text(verbatim: marker.kind.label)
                                    .font(.system(size: 9, weight: .bold).width(.expanded))
                            }
                            .foregroundStyle(OffworldLive.background)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(OffworldLiveCutShape(cut: 4).fill(tint))
                        } else {
                            HStack(spacing: 3) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.caption2.weight(.semibold))
                                Text(verbatim: marker.kind.label)
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(.systemBackground).opacity(0.75)))
                        }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .position(
                        x: CGFloat(places[index].center),
                        y: basalHeight + 12 + CGFloat(places[index].row) * 18
                    )
                }
            }
        }
    }
}

// MARK: - Coffee markers (display only)

extension MainChartView {
    /// The tap times the coffee ledger holds (72 hours at most). One small UserDefaults read.
    static func loadCoffeeTaps() -> [Date] {
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylCoffeeSample 1` shows three made-up coffees (35, 100 and 170 minutes ago).
            if BaysylDebug.arguments.contains("-BaysylCoffeeSample") {
                let now = Date()
                return [-170.0, -100, -35].map { now.addingTimeInterval($0 * 60) }
            }
        #endif
        return BaysylCoffeeLedger.load(from: .standard).taps
    }

    private var coffeeCollapse: TimeInterval {
        BaysylCoffeeMarks.collapseWithin(visibleSeconds: visibleSeconds, chartWidth: Double(viewportWidth))
    }

    private var coffeeMarks: [BaysylCoffeeMarks.Mark] {
        // The same switch as the Coffee button, and never in safe mode.
        guard coffeeSwitchOn, !BaysylLaunchGuard.shared.isSafeMode, !coffeeTaps.isEmpty else { return [] }
        return BaysylCoffeeMarks.marks(
            taps: coffeeTaps,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds),
            collapseWithin: coffeeCollapse
        )
    }

    /// The cups sit just above the bottom edge of the glucose pane: clear of the pod, sensor and workout tags
    /// (all at the top) and under the glucose line except at very low readings. While the scrubbed time is on
    /// a cup, a small chip above it says "COFFEE 7:07 am".
    @ViewBuilder private var coffeeMarkersOverlay: some View {
        let marks = coffeeMarks
        if !marks.isEmpty {
            let themed = OffworldTheme.isEnabled
            let lane = basalHeight + mainHeight - BaysylCoffeeChartMarker.size / 2 - 3
            let scrubbed = BaysylCoffeeMarks.mark(at: selection, in: marks, tolerance: coffeeCollapse / 2)
            ZStack(alignment: .topLeading) {
                ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                    let x = CGFloat(mark.fraction) * viewportWidth
                    BaysylCoffeeChartMarker(count: mark.count)
                        .position(x: x, y: lane)
                    if mark == scrubbed {
                        let text = BaysylCoffeeMarks.chipText(mark)
                        let width = CGFloat(text.count) * (themed ? 6.4 : 5.6) + 12
                        Group {
                            if themed {
                                Text(verbatim: text)
                                    .font(.system(size: 9, weight: .bold).width(.expanded))
                                    .foregroundStyle(OffworldLive.background)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(OffworldLiveCutShape(cut: 4).fill(OffworldTheme.Swatch.gold.color))
                            } else {
                                // "Coffee 7:07 am" in the stock look.
                                Text(verbatim: "Coffee" + text.dropFirst(6))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(.systemBackground).opacity(0.75)))
                            }
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .position(
                            x: min(max(x, width / 2 + 4), max(width / 2 + 4, viewportWidth - width / 2 - 4)),
                            y: lane - 17
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Sleep markers (display only)

extension MainChartView {
    /// The sleep periods that touch the visible time range, clipped to it. A handful of comparisons.
    /// Nothing in safe mode, with "Sleep on chart" off or with "Share sleep and workouts" off.
    private var sleepBands: [SleepMarkers.Band] {
        guard sleepMarkersOn, healthShareOn, !BaysylLaunchGuard.shared.isSafeMode else { return [] }
        let items = SleepMarkerStore.shared.items
        guard !items.isEmpty else { return [] }
        return SleepMarkers.bands(
            items,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds)
        )
    }

    /// Off-world: a night blue kept apart from the violet of insulin and the mint of workouts. Stock: indigo.
    private var sleepTint: Color {
        OffworldTheme.isEnabled ? OffworldLive.color(0x6F84FF) : Color.indigo
    }

    /// The wash of a sleep band: strongest at the bottom of the glucose pane and almost nothing at the top,
    /// the other way round from a workout band, so the two can be told apart where they meet.
    private func sleepWash(_ tint: Color, themed: Bool) -> LinearGradient {
        let top: Color = tint.opacity(themed ? 0.04 : 0.03)
        let bottom: Color = tint.opacity(themed ? 0.16 : 0.12)
        return LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
    }

    /// Time in bed with no asleep stage is drawn fainter than sleep.
    private func sleepStrength(_ kind: SleepMarkers.Kind) -> Double {
        kind == .inBed ? 0.6 : 1
    }

    /// A very soft band down the glucose pane from the period's start to its end, with a thin bar along the
    /// bottom edge (under the coffee cups' lane). No edge lines: the bar's ends mark the start and the end.
    @ViewBuilder private var sleepBandsOverlay: some View {
        let themed = OffworldTheme.isEnabled
        let tint = sleepTint
        let wash = sleepWash(tint, themed: themed)
        let bar: Color = tint.opacity(themed ? 0.60 : 0.45)
        let barHeight: CGFloat = 2.5
        let paneBottom: CGFloat = basalHeight + mainHeight
        ZStack(alignment: .topLeading) {
            ForEach(sleepBands, id: \.item.id) { band in
                let x0: CGFloat = CGFloat(band.startFraction) * viewportWidth
                let width: CGFloat = max(CGFloat(band.endFraction - band.startFraction) * viewportWidth, 1)
                let middle: CGFloat = x0 + width / 2
                let strength: Double = sleepStrength(band.item.kind)
                Rectangle()
                    .fill(wash)
                    .frame(width: width, height: mainHeight)
                    .position(x: middle, y: basalHeight + mainHeight / 2)
                    .opacity(strength)
                Rectangle()
                    .fill(bar)
                    .frame(width: width, height: barHeight)
                    .position(x: middle, y: paneBottom - barHeight / 2)
                    .opacity(strength)
            }
        }
    }

    /// The chip text and glyph in the look of the other chips.
    @ViewBuilder private func sleepChip(_ text: String, glyph: String, themed: Bool) -> some View {
        if themed {
            HStack(spacing: 3) {
                Image(systemName: glyph)
                    .font(.system(size: 9, weight: .bold))
                Text(verbatim: text)
                    .font(.system(size: 9, weight: .bold).width(.expanded))
            }
            .foregroundStyle(OffworldLive.background)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(OffworldLiveCutShape(cut: 4).fill(sleepTint))
        } else {
            HStack(spacing: 3) {
                Image(systemName: glyph)
                    .font(.caption2.weight(.semibold))
                Text(verbatim: text)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(Color.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(.systemBackground).opacity(0.75)))
        }
    }

    /// Shown only while the scrubbed time is inside a sleep period: "Sleep 5 h 21 min · 11:42 pm-6:10 am".
    /// It sits one row above the coffee chip's row, near the bottom of the glucose pane.
    @ViewBuilder private var sleepChipOverlay: some View {
        if let selection, let band = sleepBands.first(where: { $0.item.start <= selection && selection <= $0.item.end }) {
            let themed = OffworldTheme.isEnabled
            let text: String = SleepMarkers.detail(band.item)
            let width: Double = Double(text.count) * (themed ? 6.4 : 5.6) + 28
            let center: Double = SleepMarkers.chipCenter(band, width: width, chartWidth: Double(viewportWidth))
            let glyph: String = band.item.kind == .inBed ? "bed.double.fill" : "moon.zzz.fill"
            let y: CGFloat = basalHeight + mainHeight - 46
            sleepChip(text, glyph: glyph, themed: themed)
                .lineLimit(1)
                .fixedSize()
                .position(x: CGFloat(center), y: y)
        }
    }
}

// MARK: - Workout markers (display only)

extension MainChartView {
    /// The workouts that touch the visible time range, clipped to it. A handful of comparisons.
    private var workoutBands: [WorkoutMarkers.Band] {
        guard workoutMarkersOn else { return [] }
        return WorkoutMarkers.bands(
            WorkoutMarkerStore.shared.items,
            windowStart: scrollPosition,
            windowEnd: scrollPosition.addingTimeInterval(visibleSeconds)
        )
    }

    /// Off-world: mint, the one palette colour not used for glucose, insulin, carbs or the pod. Stock: grey.
    private var workoutTint: Color {
        OffworldTheme.isEnabled ? OffworldLive.mint : Color.secondary
    }

    /// A soft band down the glucose pane from the workout's start to its end, with a hairline at each edge
    /// that is inside the view.
    @ViewBuilder private var workoutBandsOverlay: some View {
        let themed = OffworldTheme.isEnabled
        let tint = workoutTint
        ZStack(alignment: .topLeading) {
            ForEach(workoutBands, id: \.item.id) { band in
                let x0 = CGFloat(band.startFraction) * viewportWidth
                let x1 = CGFloat(band.endFraction) * viewportWidth
                let width = max(x1 - x0, 1)
                Rectangle()
                    .fill(LinearGradient(
                        colors: [tint.opacity(themed ? 0.22 : 0.16), tint.opacity(themed ? 0.07 : 0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                    .frame(width: width, height: mainHeight)
                    .position(x: x0 + width / 2, y: basalHeight + mainHeight / 2)
                Path { path in
                    if !band.startsBefore {
                        path.move(to: CGPoint(x: x0, y: basalHeight))
                        path.addLine(to: CGPoint(x: x0, y: basalHeight + mainHeight))
                    }
                    if !band.endsAfter {
                        path.move(to: CGPoint(x: x1, y: basalHeight))
                        path.addLine(to: CGPoint(x: x1, y: basalHeight + mainHeight))
                    }
                }
                .stroke(tint.opacity(themed ? 0.55 : 0.35), lineWidth: 0.75)

                // The workout's heart rate: a thin red line on its own hidden scale, in a strip under the
                // chips. Over the band, behind the canvas (so behind the glucose line). At most 60 points.
                if let trace = WorkoutMarkerStore.shared.heart[band.item.id], trace.points.count > 1 {
                    let line = Path { path in
                        for (index, point) in trace.points.enumerated() {
                            let x = CGFloat(point.date.timeIntervalSince(scrollPosition) / visibleSeconds) * viewportWidth
                            let y = basalHeight + mainHeight * CGFloat(
                                WorkoutMarkers.traceY(bpm: point.bpm, maximumHeartRate: maxHeartRateInUse)
                            )
                            if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                    }
                    .stroke(
                        workoutHeartColor,
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                    )
                    if themed {
                        line.shadow(color: workoutHeartColor.opacity(0.7), radius: 3)
                    } else {
                        line
                    }
                }
            }
        }
    }

    /// The maximum heart rate the zones and the line's scale use.
    private var maxHeartRateInUse: Int {
        HeartZones.inUse(stored: storedMaxHeartRate, auto: autoMaxHeartRate).value
    }

    private var workoutHeartColor: Color {
        OffworldTheme.isEnabled ? Color(red: 1.0, green: 0.23, blue: 0.30) : Color.red
    }

    /// Estimated chip width, only used to keep chips apart and inside the chart.
    private func workoutChipWidth(_ text: String, themed: Bool) -> Double {
        Double(text.count) * (themed ? 7.3 : 6.2) + 28
    }

    /// The chip at the top of the glucose pane: glyph, kind, length, and a red heart with the average heart
    /// rate and its zone. While the selected time is inside the workout it also carries distance, the
    /// highest heart rate and the heart rate at that time.
    @ViewBuilder private var workoutChipsOverlay: some View {
        let bands = workoutBands
        if !bands.isEmpty {
            let themed = OffworldTheme.isEnabled
            let tint = workoutTint
            let selected = selection.flatMap { WorkoutMarkers.item(at: $0, in: bands.map(\.item)) }
            let usesMiles = Locale.current.measurementSystem == .us
            let chips = bands.map { band in
                WorkoutMarkers.chip(
                    band.item,
                    trace: WorkoutMarkerStore.shared.heart[band.item.id],
                    maximumHeartRate: maxHeartRateInUse,
                    zoneBounds: HeartZones.decode(storedHeartZones),
                    selected: band.item.id == selected?.id ? selection : nil,
                    usesMiles: usesMiles
                )
            }
            let texts = chips.map(\.flat)
            let places = WorkoutMarkers.chipPlaces(
                bands: bands,
                widths: texts.map { workoutChipWidth($0, themed: themed) },
                chartWidth: Double(viewportWidth),
                // The pod tags sit on the top row beside their rules; the sensor tags on whichever row they took.
                blockedTopRow: podTagRanges,
                blockedRows: sensorTagRows
            )
            ZStack(alignment: .topLeading) {
                ForEach(Array(bands.enumerated()), id: \.element.item.id) { index, band in
                    Group {
                        if themed {
                            HStack(spacing: 3) {
                                Image(systemName: band.item.kind.glyph)
                                    .font(.system(size: 9, weight: .bold))
                                Text(verbatim: chips[index].lead)
                                    .font(.system(size: 9, weight: .bold).width(.expanded))
                                if let heart = chips[index].heart {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(Color(red: 0.80, green: 0.05, blue: 0.16))
                                        .padding(.leading, 3)
                                    Text(verbatim: heart)
                                        .font(.system(size: 9, weight: .bold).width(.expanded))
                                }
                            }
                            .foregroundStyle(OffworldLive.background)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(OffworldLiveCutShape(cut: 4).fill(tint))
                        } else {
                            HStack(spacing: 3) {
                                Image(systemName: band.item.kind.glyph)
                                    .font(.caption2.weight(.semibold))
                                Text(verbatim: chips[index].lead)
                                    .font(.caption2.weight(.semibold))
                                if let heart = chips[index].heart {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 8, weight: .semibold))
                                        .foregroundStyle(Color.red)
                                        .padding(.leading, 3)
                                    Text(verbatim: heart)
                                        .font(.caption2.weight(.semibold))
                                }
                            }
                            .foregroundStyle(Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color(.systemBackground).opacity(0.75)))
                        }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .position(
                        x: CGFloat(places[index].center),
                        y: basalHeight + 12 + CGFloat(places[index].row) * 18
                    )
                }
            }
        }
    }
}
