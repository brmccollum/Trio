import Charts
import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import Trio

/// Tests for the Off-world Live Activity: the chart's geometry (how readings become a handful of paths),
/// the trend glyph, the palette, and the gate that holds back a push equal to what is already showing.
/// Pure: made-up numbers. Nothing here touches Core Data, ActivityKit, the pump or the network.
@Suite("Trio live chart tests") struct TrioLiveChartTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let utc = TimeZone(secondsFromGMT: 0)!

    /// Readings every `step` seconds ending two minutes before `now`, oldest first.
    private func readings(_ values: [Double], step: TimeInterval = 300) -> [TrioLiveChart.Reading] {
        values.enumerated().map { index, value in
            TrioLiveChart.Reading(
                date: now.addingTimeInterval(-120 - Double(values.count - 1 - index) * step),
                mgdL: value
            )
        }
    }

    private func input(_ values: [Double], step: TimeInterval = 300) -> TrioLiveChart.Input {
        TrioLiveChart.Input(readings: readings(values, step: step), low: 70, high: 180, target: 100, now: now)
    }

    private let size = CGSize(width: 320, height: 80)

    // MARK: - Bands

    @Test("At or below low is low, at or above high is high") func bands() {
        #expect(TrioLiveChart.band(70, low: 70, high: 180) == .low)
        #expect(TrioLiveChart.band(71, low: 70, high: 180) == .inRange)
        #expect(TrioLiveChart.band(179, low: 70, high: 180) == .inRange)
        #expect(TrioLiveChart.band(180, low: 70, high: 180) == .high)
    }

    // MARK: - Preparing readings

    @Test("Readings are sorted, cut to the window and stripped of empty values") func prepared() {
        let start = now.addingTimeInterval(-3600)
        let mixed = [
            TrioLiveChart.Reading(date: now.addingTimeInterval(-60), mgdL: 120),
            TrioLiveChart.Reading(date: now.addingTimeInterval(-7200), mgdL: 90),
            TrioLiveChart.Reading(date: now.addingTimeInterval(-600), mgdL: 0),
            TrioLiveChart.Reading(date: now.addingTimeInterval(-1800), mgdL: 110)
        ]
        let result = TrioLiveChart.prepared(mixed, from: start)
        #expect(result.map(\.mgdL) == [110, 120])
    }

    @Test("A one-minute sensor is thinned to the cap and keeps its newest reading") func thinned() {
        let dense = readings((0 ..< 350).map { 100 + Double($0 % 7) }, step: 60)
        let result = TrioLiveChart.prepared(dense, from: now.addingTimeInterval(-6 * 3600))
        #expect(result.count == TrioLiveChart.maxPoints)
        #expect(result.last == dense.last)
        #expect(result.first == dense.first)
    }

    // MARK: - Runs

    @Test("Readings in one band make one run") func oneRun() {
        let split = TrioLiveChart.runs(readings([110, 112, 115, 113]), low: 70, high: 180)
        #expect(split.runs.count == 1)
        #expect(split.runs.first?.band == .inRange)
        #expect(split.runs.first?.points.count == 4)
        #expect(split.dots.isEmpty)
    }

    @Test("A band change ends the run on the first reading of the new band") func joinedRuns() {
        let split = TrioLiveChart.runs(readings([150, 170, 190, 200, 175]), low: 70, high: 180)
        // 150, 170, 190 | 190, 200, 175. The 175 left over already belongs to the run before it.
        #expect(split.runs.map(\.band) == [.inRange, .high])
        #expect(split.runs.map(\.points.count) == [3, 3])
        #expect(split.dots.isEmpty)
    }

    @Test("A gap longer than eleven minutes breaks the line; a lone reading is a dot") func gaps() {
        var points = readings([110, 112, 114])
        points.append(TrioLiveChart.Reading(date: points[2].date.addingTimeInterval(1800), mgdL: 120))
        let split = TrioLiveChart.runs(points, low: 70, high: 180)
        #expect(split.runs.count == 1)
        #expect(split.runs.first?.points.count == 3)
        #expect(split.dots.map(\.mgdL) == [120])
    }

    // MARK: - Layout

    @Test("High sits above target, target above low, all inside the drawing") func thresholds() {
        let layout = TrioLiveChart.layout(input([110, 120, 130]), size: size, timeZone: utc)
        #expect(layout.highY < layout.targetY)
        #expect(layout.targetY < layout.lowY)
        #expect(layout.highY > 0)
        #expect(layout.lowY < size.height)
    }

    @Test("The range is 39 to 300 unless the data goes further") func domain() {
        let usual = TrioLiveChart.domain(input([110, 120]), readings: readings([110, 120]))
        #expect(usual.min == 39)
        #expect(usual.max == 300)
        let wide = TrioLiveChart.domain(input([35, 340]), readings: readings([35, 340]))
        #expect(wide.min == 35)
        #expect(wide.max == 340)
        var small = input([110])
        small.small = true
        #expect(TrioLiveChart.domain(small, readings: readings([110])).max == 220)
        #expect(TrioLiveChart.domain(small, readings: readings([110])).start == now.addingTimeInterval(-3 * 3600))
    }

    @Test("The window runs on to the end of the forecast") func forecastWindow() {
        var withCone = input([110, 120])
        withCone.forecastAnchor = now
        withCone.coneMin = Array(repeating: 100, count: 24)
        withCone.coneMax = Array(repeating: 140, count: 24)
        let domain = TrioLiveChart.domain(withCone, readings: withCone.readings)
        #expect(domain.end == now.addingTimeInterval(24 * 300))
        let layout = TrioLiveChart.layout(withCone, size: size, timeZone: utc)
        #expect(layout.cone.count == 48)
        #expect(layout.coneMiddle.count == 24)
        #expect(layout.forecastLines.isEmpty)
    }

    @Test("Forecast lines are placed one point per value") func forecastLines() {
        var withLines = input([110, 120])
        withLines.forecastAnchor = now
        withLines.forecastLines = [
            .init(type: "iob", values: [120, 118, 116]),
            .init(type: "zt", values: [120]),
            .init(type: "cob", values: [120, 130, 140, 150])
        ]
        let layout = TrioLiveChart.layout(withLines, size: size, timeZone: utc)
        #expect(layout.forecastLines.map(\.type) == ["iob", "cob"])
        #expect(layout.forecastLines.map(\.points.count) == [3, 4])
        #expect(layout.cone.isEmpty)
    }

    @Test("One grid line per whole hour of the window") func hours() {
        // `now` is 1,800,000,000 s, a whole hour in UTC: the six hours before it each start inside the window.
        let layout = TrioLiveChart.layout(input([110, 120]), size: size, timeZone: utc)
        #expect(layout.hourXs.count == 6)
        #expect(layout.hourXs.allSatisfy { $0 >= 0 && $0 <= size.width })
    }

    @Test("The newest reading is marked, and sits to the right of the others") func newest() throws {
        let layout = TrioLiveChart.layout(input([110, 150, 190]), size: size, timeZone: utc)
        let last = try #require(layout.last)
        #expect(last.band == .high)
        let others = layout.strokes.flatMap(\.points).map(\.x)
        #expect(others.allSatisfy { $0 <= last.point.x })
    }

    @Test("The drawing does not grow with the number of readings") func bounded() {
        let dense = TrioLiveChart.layout(
            input((0 ..< 360).map { 110 + Double($0 % 5) }, step: 60),
            size: size,
            timeZone: utc
        )
        #expect(dense.strokes.count == 1)
        #expect(dense.strokes.flatMap(\.points).count == TrioLiveChart.maxPoints)
    }

    @Test("A running override is clipped to the window; a finished one is not drawn") func bars() {
        var withBars = input([110, 120])
        withBars.bars = [
            .init(kind: .override, start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(3600), mgdL: 150),
            .init(kind: .tempTarget, start: now.addingTimeInterval(-9 * 3600), end: now.addingTimeInterval(-8 * 3600), mgdL: 140)
        ]
        let layout = TrioLiveChart.layout(withBars, size: size, timeZone: utc)
        #expect(layout.bars.count == 1)
        #expect(layout.bars.first?.kind == .override)
        #expect(layout.bars.first?.end.x == size.width)
    }

    @Test("Nothing to draw in no space") func empty() {
        #expect(TrioLiveChart.layout(input([110, 120]), size: .zero) == TrioLiveChart.Layout())
    }

    // MARK: - Trend glyph

    @Test("Trend arrows become an angle and a count") func trend() {
        #expect(TrioLiveChart.trend(from: "→") == .init(degrees: 0, count: 1))
        #expect(TrioLiveChart.trend(from: "↗︎") == .init(degrees: -45, count: 1))
        #expect(TrioLiveChart.trend(from: "↘︎") == .init(degrees: 45, count: 1))
        #expect(TrioLiveChart.trend(from: "↑↑") == .init(degrees: -90, count: 2))
        #expect(TrioLiveChart.trend(from: "↓↓↓") == .init(degrees: 90, count: 3))
        #expect(TrioLiveChart.trend(from: "↔︎") == nil)
        #expect(TrioLiveChart.trend(from: nil) == nil)
        #expect(TrioLiveChart.trend(from: "") == nil)
    }

    @Test("Every direction the app can send is either a glyph or the no-trend sign") func allDirections() {
        let all: [BloodGlucose.Direction] = [
            .tripleUp, .doubleUp, .singleUp, .fortyFiveUp, .flat, .fortyFiveDown,
            .singleDown, .doubleDown, .tripleDown, .none, .notComputable, .rateOutOfRange
        ]
        for direction in all {
            let symbol = direction.symbol
            #expect(TrioLiveChart.trend(from: symbol) != nil || symbol == "↔︎")
        }
    }

    // MARK: - Palette and values

    @Test("The shared palette equals the phone theme's") func palette() {
        typealias Swatch = OffworldTheme.Swatch
        #expect(OffworldLive.Hex.background == Swatch.background.rawValue)
        #expect(OffworldLive.Hex.backgroundLift == Swatch.backgroundLift.rawValue)
        #expect(OffworldLive.Hex.panel == Swatch.panel.rawValue)
        #expect(OffworldLive.Hex.panelRaised == Swatch.panelRaised.rawValue)
        #expect(OffworldLive.Hex.gold == Swatch.gold.rawValue)
        #expect(OffworldLive.Hex.silver == Swatch.silver.rawValue)
        #expect(OffworldLive.Hex.brass == Swatch.brass.rawValue)
        #expect(OffworldLive.Hex.copper == Swatch.copper.rawValue)
        #expect(OffworldLive.Hex.ink == Swatch.ink.rawValue)
        #expect(OffworldLive.Hex.muted == Swatch.muted.rawValue)
        #expect(OffworldLive.Hex.cyan == Swatch.cyan.rawValue)
        #expect(OffworldLive.Hex.amber == Swatch.amber.rawValue)
        #expect(OffworldLive.Hex.pink == Swatch.pink.rawValue)
        #expect(OffworldLive.Hex.mint == Swatch.mint.rawValue)
        #expect(OffworldLive.Hex.violet == Swatch.violet.rawValue)
        #expect(OffworldLive.Hex.carbGold == Swatch.carbGold.rawValue)
        #expect(OffworldLive.Hex.magenta == Swatch.magenta.rawValue)
        #expect(OffworldLive.Hex.sunset == Swatch.sunset.rawValue)
        #expect(OffworldLive.Hex.chrome == Swatch.chrome.rawValue)
    }

    private func state(
        bg: String = "146",
        unit: String = "mg/dL",
        date: Date? = Date(timeIntervalSince1970: 1_800_000_000),
        offworld: Bool? = true,
        override: Bool = false
    ) -> LiveActivityAttributes.ContentState {
        LiveActivityAttributes.ContentState(
            unit: unit,
            bg: bg,
            direction: "→",
            change: "+1",
            date: date,
            highGlucose: 180,
            lowGlucose: 70,
            target: 100,
            glucoseColorScheme: "staticColor",
            useDetailedViewIOS: true,
            useDetailedViewWatchOS: false,
            detailedViewState: LiveActivityAttributes.ContentAdditionalState(
                chart: [
                    .init(value: 140, date: now.addingTimeInterval(-420)),
                    .init(value: 146, date: now.addingTimeInterval(-120))
                ],
                rotationDegrees: 0,
                cob: 14,
                iob: 2.5,
                tdd: 38.4,
                isOverrideActive: override,
                overrideName: "Exercise",
                overrideDate: now.addingTimeInterval(-600),
                overrideDuration: 0,
                overrideTarget: 150,
                isTempTargetActive: false,
                tempTargetName: "",
                tempTargetDate: LiveActivityAttributes.ContentState.noDate,
                tempTargetDuration: 0,
                tempTargetTarget: 0,
                widgetItems: LiveActivityAttributes.LiveActivityItem.defaultItems,
                minForecast: [140, 135, 130],
                maxForecast: [150, 155, 160],
                forecastLines: [],
                forecastDisplayType: "cone"
            ),
            isInitialState: false,
            offworld: offworld
        )
    }

    @Test("The number's band follows the display unit") func numberBand() {
        #expect(OffworldLive.band(state(bg: "146")) == .inRange)
        #expect(OffworldLive.band(state(bg: "70")) == .low)
        #expect(OffworldLive.band(state(bg: "180")) == .high)
        #expect(OffworldLive.band(state(bg: "--")) == nil)
        #expect(OffworldLive.band(state(bg: "5,6", unit: "mmol/L")) == .inRange)
        // 70 and 180 mg/dL are 3.9 and 10.0 mmol/L.
        #expect(OffworldLive.band(state(bg: "3.9", unit: "mmol/L")) == .low)
        #expect(OffworldLive.band(state(bg: "5.6", unit: "mmol/L")) == .inRange)
        #expect(OffworldLive.band(state(bg: "10.0", unit: "mmol/L")) == .high)
    }

    @Test("Thresholds and insulin read as the stock labels do") func readouts() {
        #expect(OffworldLive.threshold(180, unit: "mg/dL") == "180")
        #expect(OffworldLive.threshold(180, unit: "mmol/L") == "10.0")
        #expect(OffworldLive.time(nil) == "--")
        #expect(OffworldLive.insulin(2) == "2")
    }

    @Test("A content state becomes chart input in mg/dL, with the stock rule for an open-ended override") func chartInput() {
        let made = TrioLiveChart.Input(state: state(override: true), now: now, small: false)
        #expect(made.readings.map(\.mgdL) == [140, 146])
        #expect(made.low == 70 && made.high == 180 && made.target == 100)
        #expect(made.coneMin == [140, 135, 130])
        #expect(made.forecastLines.isEmpty)
        #expect(made.bars.count == 1)
        #expect(made.bars.first?.end == now.addingTimeInterval(7200))
        #expect(made.bars.first?.mgdL == 150)
    }

    // MARK: - Pod timeline

    @Test("No expiry, no markers") func podNone() {
        #expect(PodTimeline.markers(expiresAt: nil, windowStart: now, windowEnd: now.addingTimeInterval(3600)).isEmpty)
        #expect(PodTimeline.chip(expiresAt: nil, now: now) == nil)
        let expires = now.addingTimeInterval(600)
        #expect(PodTimeline.markers(expiresAt: expires, windowStart: now, windowEnd: now).isEmpty)
    }

    @Test("The 72-hour mark is drawn when it is inside the window, at its place") func podExpiry() {
        let expires = now.addingTimeInterval(90 * 60)
        let markers = PodTimeline.markers(
            expiresAt: expires,
            windowStart: now.addingTimeInterval(-3 * 3600),
            windowEnd: now.addingTimeInterval(3 * 3600)
        )
        #expect(markers.map(\.kind) == [.expires])
        #expect(markers.first?.date == expires)
        #expect(markers.first?.fraction == 0.75)
        // Three hours away with two hours of future on the chart: not drawn.
        #expect(PodTimeline.markers(
            expiresAt: now.addingTimeInterval(3 * 3600),
            windowStart: now.addingTimeInterval(-4 * 3600),
            windowEnd: now.addingTimeInterval(2 * 3600)
        ).isEmpty)
    }

    @Test("The change is 72 hours before expiry and the hard stop 8 hours after") func podChangeAndEnd() {
        // Pod changed two hours ago.
        let fresh = now.addingTimeInterval(70 * 3600)
        let past = PodTimeline.markers(
            expiresAt: fresh,
            windowStart: now.addingTimeInterval(-6 * 3600),
            windowEnd: now.addingTimeInterval(2 * 3600)
        )
        #expect(past.map(\.kind) == [.changed])
        #expect(past.first?.date == now.addingTimeInterval(-2 * 3600))
        #expect(past.first?.fraction == 0.5)
        // A wide window around an old pod shows both the 72-hour mark and the stop, in time order.
        let old = now.addingTimeInterval(-3600)
        let both = PodTimeline.markers(
            expiresAt: old,
            windowStart: now.addingTimeInterval(-12 * 3600),
            windowEnd: now.addingTimeInterval(12 * 3600)
        )
        #expect(both.map(\.kind) == [.expires, .ends])
        #expect(both.last?.date == now.addingTimeInterval(7 * 3600))
        // The window's own edges count as inside.
        let edge = PodTimeline.markers(expiresAt: fresh, windowStart: now.addingTimeInterval(-2 * 3600), windowEnd: now)
        #expect(edge.map(\.fraction) == [0])
    }

    @Test("The reminder appears two hours before 72 hours and goes when the pod has stopped") func podChip() {
        #expect(PodTimeline.chip(expiresAt: now.addingTimeInterval(2 * 3600 + 1), now: now) == nil)
        let soon = now.addingTimeInterval(100 * 60)
        #expect(PodTimeline.chip(expiresAt: soon, now: now) == .expires(soon))
        let passed = now.addingTimeInterval(-3600)
        #expect(PodTimeline.chip(expiresAt: passed, now: now) == .ends(now.addingTimeInterval(7 * 3600)))
        #expect(PodTimeline.chip(expiresAt: now.addingTimeInterval(-8 * 3600), now: now) == nil)
    }

    @Test("The themed chart places the pod's 72-hour mark only when the forecast reaches it") func podOnLiveChart() {
        var withPod = input([110, 120])
        withPod.podExpiresAt = now.addingTimeInterval(3600)
        #expect(TrioLiveChart.layout(withPod, size: size, timeZone: utc).pod.isEmpty)
        withPod.forecastAnchor = now
        withPod.coneMin = Array(repeating: 100, count: 24)
        withPod.coneMax = Array(repeating: 140, count: 24)
        let placed = TrioLiveChart.layout(withPod, size: size, timeZone: utc).pod
        #expect(placed.map(\.kind) == [.expires])
        // Seven of the window's eight hours in.
        #expect(placed.first?.x == size.width * 7 / 8)
    }

    // MARK: - Push gate

    @Test("An equal state is held back, a changed one goes out") func gateHoldsEqual() {
        var gate = LiveActivityPushGate()
        let results = [
            gate.shouldPush(state(), activityID: "a", now: now),
            gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(2)),
            gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(30)),
            gate.shouldPush(state(bg: "147"), activityID: "a", now: now.addingTimeInterval(31)),
            gate.shouldPush(state(offworld: nil), activityID: "a", now: now.addingTimeInterval(32))
        ]
        #expect(results == [true, false, false, true, true])
        #expect(gate.skipped == 2)
    }

    @Test("An equal state goes out again after four minutes, and at once for another activity") func gateRepairs() {
        var gate = LiveActivityPushGate()
        let results = [
            gate.shouldPush(state(), activityID: "a", now: now),
            gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(239)),
            gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(240)),
            gate.shouldPush(state(), activityID: "b", now: now.addingTimeInterval(241))
        ]
        #expect(results == [true, false, true, true])
    }

    @Test("A state with no determination time is always sent; reset forgets") func gateEdges() {
        var gate = LiveActivityPushGate()
        var results = [
            gate.shouldPush(state(date: nil), activityID: "a", now: now),
            gate.shouldPush(state(date: nil), activityID: "a", now: now.addingTimeInterval(1)),
            gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(2))
        ]
        gate.reset()
        results.append(gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(3)))
        // A clock that moved backwards never holds a push back.
        results.append(gate.shouldPush(state(), activityID: "a", now: now.addingTimeInterval(-100)))
        #expect(results == [true, true, true, true, true])
    }

    @Test("Two states built from the same data are equal (no clock in them)") func stableState() {
        let reading = now.addingTimeInterval(-120)
        let glucose = [118, 116, 114].enumerated().map {
            GlucoseData(glucose: $0.element, date: reading.addingTimeInterval(Double(-$0.offset) * 300), direction: .flat)
        }
        let determination = DeterminationData(
            cob: 14,
            tdd: 38,
            target: 100,
            date: reading,
            minForecast: [110, 108],
            maxForecast: [120, 124],
            forecastLines: []
        )
        func make() -> LiveActivityAttributes.ContentState {
            LiveActivityAttributes.ContentState(
                new: glucose[0],
                prev: glucose[1],
                units: .mgdL,
                chart: glucose,
                settings: TrioSettings(),
                determination: determination,
                iob: 2.5,
                override: nil,
                tempTarget: nil,
                widgetItems: LiveActivityAttributes.LiveActivityItem.defaultItems
            )
        }
        let first = make()
        Thread.sleep(forTimeInterval: 0.02)
        let second = make()
        #expect(first == second)
        #expect(first.detailedViewState.overrideDate == LiveActivityAttributes.ContentState.noDate)
        #expect(first.detailedViewState.isOverrideActive == false)
    }

    // MARK: - Render cost

    /// The stock chart's marks, copied here as a yardstick (the stock view itself needs an ActivityKit context
    /// and lives in the extension): the three rules, the forecast cone, and one point with its shadow per reading.
    private struct StockLikeChart: View {
        let state: LiveActivityAttributes.ContentState
        let now: Date

        var body: some View {
            let detail = state.detailedViewState
            Chart {
                RuleMark(y: .value("High", state.highGlucose)).lineStyle(.init(lineWidth: 1, dash: [5]))
                RuleMark(y: .value("Low", state.lowGlucose)).lineStyle(.init(lineWidth: 1, dash: [5]))
                RuleMark(y: .value("Target", state.target)).lineStyle(.init(lineWidth: 1.5))
                ForEach(detail.minForecast.indices, id: \.self) { index in
                    AreaMark(
                        x: .value("Time", now.addingTimeInterval(Double(index) * 300)),
                        yStart: .value("Min", detail.minForecast[index]),
                        yEnd: .value("Max", detail.maxForecast[index])
                    )
                    .foregroundStyle(Color.blue.opacity(0.5))
                }
                ForEach(detail.chart, id: \.self) { item in
                    PointMark(x: .value("Time", item.date), y: .value("Value", item.value))
                        .symbolSize(16)
                        .shadow(color: Color.black.opacity(0.25), radius: 2, x: 0, y: 0)
                        .foregroundStyle(Color.green)
                }
            }
            .chartYScale(domain: Decimal(39) ... Decimal(300))
            .chartYAxis(.hidden)
            .chartXScale(domain: now.addingTimeInterval(-6 * 3600) ... now.addingTimeInterval(7200))
        }
    }

    private func seventyTwoReadings() -> LiveActivityAttributes.ContentState {
        let base = state()
        let detail = base.detailedViewState
        let chart = (0 ..< 72).map { index in
            LiveActivityAttributes.ChartItem(
                value: Decimal(110 + Int(40 * sin(Double(index) / 9))),
                date: now.addingTimeInterval(-120 - Double(71 - index) * 300)
            )
        }
        return LiveActivityAttributes.ContentState(
            unit: base.unit,
            bg: base.bg,
            direction: base.direction,
            change: base.change,
            date: now,
            highGlucose: 180,
            lowGlucose: 70,
            target: 100,
            glucoseColorScheme: base.glucoseColorScheme,
            useDetailedViewIOS: true,
            useDetailedViewWatchOS: false,
            detailedViewState: LiveActivityAttributes.ContentAdditionalState(
                chart: chart,
                rotationDegrees: 0,
                cob: detail.cob,
                iob: detail.iob,
                tdd: detail.tdd,
                isOverrideActive: false,
                overrideName: "",
                overrideDate: LiveActivityAttributes.ContentState.noDate,
                overrideDuration: 0,
                overrideTarget: 0,
                isTempTargetActive: false,
                tempTargetName: "",
                tempTargetDate: LiveActivityAttributes.ContentState.noDate,
                tempTargetDuration: 0,
                tempTargetTarget: 0,
                widgetItems: detail.widgetItems,
                minForecast: (0 ..< 24).map { 120 - $0 },
                maxForecast: (0 ..< 24).map { 130 + $0 * 2 },
                forecastLines: [],
                forecastDisplayType: "cone"
            ),
            isInitialState: false,
            offworld: true
        )
    }

    @MainActor private func seconds<Content: View>(renders: Int, _ view: Content) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< renders {
            let renderer = ImageRenderer(content: view.frame(width: 330, height: 80))
            renderer.scale = 3
            _ = renderer.uiImage
        }
        return CFAbsoluteTimeGetCurrent() - start
    }

    /// A yardstick, not a guarantee about the phone: both drawings rendered to an image here, same size,
    /// same 72 readings. The numbers are printed; the test only fails if the themed chart is the slower one.
    @MainActor @Test("The themed chart renders faster than a chart with one mark per reading") func renderCost() {
        let state = seventyTwoReadings()
        _ = seconds(renders: 2, OffworldLiveChart(state: state, now: now))
        _ = seconds(renders: 2, StockLikeChart(state: state, now: now))
        let themed = seconds(renders: 20, OffworldLiveChart(state: state, now: now))
        let stock = seconds(renders: 20, StockLikeChart(state: state, now: now))
        print("TrioLiveChart render cost, 20 renders each: themed \(themed) s, one mark per reading \(stock) s")
        #expect(themed < stock)
    }
}
