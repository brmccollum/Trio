import Charts
import Foundation
import SwiftUI

struct GlucoseChartView: View {
    let state: WatchState
    let glucoseValues: [(date: Date, glucose: Double, color: Color)]
    /// Off-world only: true while this page is the one showing and nothing covers it (moving decoration).
    var motion: Bool = false
    /// Off-world only: changes when the glitch reveal should play.
    var glitchTick: Int = 0

    @State private var timeWindow: TimeWindow = .threeHours

    enum TimeWindow: Int {
        case threeHours = 3
        case sixHours = 6
        case twelveHours = 12
        case twentyFourHours = 24

        var next: TimeWindow {
            switch self {
            case .threeHours: return .sixHours
            case .sixHours: return .twelveHours
            case .twelveHours: return .twentyFourHours
            case .twentyFourHours: return .threeHours
            }
        }
    }

    private var futureOffset: TimeInterval {
        guard state.showForecast else { return 0 }
        let now = Date()
        if state.isForecastCone {
            return forecastConePoints.last?.date.timeIntervalSince(now) ?? (2 * 3600)
        } else {
            let maxLineDate = forecastLinePoints.map(\.date).max()
            return maxLineDate?.timeIntervalSince(now) ?? (2 * 3600)
        }
    }

    private var pastOffset: TimeInterval {
        let totalWindowDuration = Double(timeWindow.rawValue) * 3600
        return -(totalWindowDuration - futureOffset)
    }

    private var xAxisDomain: ClosedRange<Date> {
        let now = Date()
        let startDate = now.addingTimeInterval(pastOffset)
        let endDate = now.addingTimeInterval(futureOffset)
        return startDate ... max(now, endDate)
    }

    private var filteredValues: [(date: Date, glucose: Double, color: Color)] {
        let cutoffDate = Date().addingTimeInterval(pastOffset)
        return glucoseValues.filter { $0.date >= cutoffDate }
    }

    struct ForecastConePoint: Identifiable {
        var id: Date { date }
        var date: Date
        var min: Double
        var max: Double
    }

    struct ForecastLinePoint: Identifiable {
        var id: String { "\(type)-\(date.timeIntervalSince1970)" }
        var type: String
        var date: Date
        var value: Double
    }

    private var forecastConePoints: [ForecastConePoint] {
        guard state.showForecast, state.isForecastCone, let anchorDate = state.forecastStartDate else { return [] }

        let minForecast = state.forecastConeMin
        let maxForecast = state.forecastConeMax
        let count = min(minForecast.count, maxForecast.count)

        var pts: [ForecastConePoint] = []
        for i in 0 ..< count {
            let date = anchorDate.addingTimeInterval(TimeInterval(i * 300))
            let yMin = minForecast[i]
            let yMax = maxForecast[i]

            if yMin == yMax {
                pts.append(ForecastConePoint(date: date, min: yMin - 1, max: yMax + 1))
            } else {
                pts.append(ForecastConePoint(date: date, min: yMin, max: yMax))
            }
        }
        return pts
    }

    private var forecastLinePoints: [ForecastLinePoint] {
        guard state.showForecast, !state.isForecastCone, let anchorDate = state.forecastStartDate else { return [] }

        var pts: [ForecastLinePoint] = []
        for (type, values) in state.forecastLines {
            for i in 0 ..< values.count {
                let date = anchorDate.addingTimeInterval(TimeInterval(i * 300))
                pts.append(ForecastLinePoint(type: type, date: date, value: values[i]))
            }
        }
        return pts
    }

    var glucosePointSize: CGFloat {
        switch timeWindow {
        case .threeHours: return 18
        case .sixHours: return 14
        case .twelveHours: return 10
        case .twentyFourHours: return 6
        }
    }

    private var yAxisBounds: (min: Double, max: Double)? {
        let values = filteredValues.map(\.glucose) +
            forecastConePoints.flatMap { [$0.min, $0.max] } +
            forecastLinePoints.map(\.value)

        guard let minValue = values.min(),
              let maxValue = values.max()
        else {
            return nil
        }
        return (minValue, maxValue)
    }

    private var yAxisDomain: ClosedRange<Double> {
        guard let bounds = yAxisBounds else { return 0 ... 1 }
        let padding = max((bounds.max - bounds.min) * 0.20, 10)
        return (bounds.min - padding) ... (bounds.max + padding)
    }

    private var yAxisValues: [Double] {
        guard let bounds = yAxisBounds else { return [] }
        guard bounds.min != bounds.max else { return [bounds.min] }
        let middle = roundedUpMiddle(for: bounds)
        return [bounds.min, middle, bounds.max].reduce(into: [Double]()) { values, value in
            guard !values.contains(where: { abs($0 - value) < 0.0001 }) else { return }
            values.append(value)
        }
    }

    private func roundedUpMiddle(for bounds: (min: Double, max: Double)) -> Double {
        let step = bounds.max < 40 ? 0.1 : 1
        let middle = (bounds.min + bounds.max) / 2
        return ceil(middle / step) * step
    }

    private func formattedYAxisLabel(for glucose: Double) -> String {
        glucose < 40 ? String(format: "%.1f", glucose) : "\(Int(glucose))"
    }

    private var theme: Bool { state.offworldTheme }

    // MARK: - Off-world trace (theme on only), in the phone chart's visual language

    struct TracePoint: Identifiable {
        var id: Date { date }
        let date: Date
        let glucose: Double
        let color: Color
    }

    struct TraceRun: Identifiable {
        let id: Int
        let color: Color
        var points: [TracePoint]
    }

    /// Readings more than this far apart are never joined by the line (same value as the phone).
    static let maxGap: TimeInterval = 11 * 60

    /// Splits readings into gap-free runs of one colour each (the colour the phone gave each reading: cyan in
    /// range, amber high, stock low colour). A run that changes colour ends on the first reading of the new
    /// colour, so the line stays joined. Readings with no close neighbour stay dots. When the readings carry
    /// more than four colours (the phone's dynamic colour scheme), there is no line: dots, as on the phone.
    static func trace(_ values: [(date: Date, glucose: Double, color: Color)]) -> (runs: [TraceRun], dots: [TracePoint]) {
        let points = values.map { TracePoint(date: $0.date, glucose: $0.glucose, color: $0.color) }
        var colors: [Color] = []
        for point in points where !colors.contains(point.color) {
            colors.append(point.color)
            if colors.count > 4 { return ([], points) }
        }
        var runs: [TraceRun] = []
        var dots: [TracePoint] = []
        var current: TraceRun?
        var joined = false // the current run's first point already belongs to the run before it
        var nextID = 0
        func close() {
            guard let run = current else { return }
            if run.points.count > 1 {
                runs.append(run)
            } else if !joined, let only = run.points.first {
                dots.append(only)
            }
        }
        for point in points {
            if var run = current, let last = run.points.last, point.date.timeIntervalSince(last.date) <= maxGap {
                run.points.append(point)
                current = run
                if point.color != run.color {
                    close()
                    nextID += 1
                    current = TraceRun(id: nextID, color: point.color, points: [point])
                    joined = true
                }
            } else {
                close()
                nextID += 1
                current = TraceRun(id: nextID, color: point.color, points: [point])
                joined = false
            }
        }
        close()
        return (runs, dots)
    }

    /// The low and high thresholds that fall inside the visible range, with the phone's colours.
    private var thresholdLines: [(value: Double, color: Color)] {
        guard theme, yAxisBounds != nil else { return [] }
        var lines: [(Double, Color)] = []
        if let high = state.chartHighGlucose, yAxisDomain.contains(high) { lines.append((high, WatchOffworldTheme.amber)) }
        if let low = state.chartLowGlucose, yAxisDomain.contains(low) { lines.append((low, Color.loopRed)) }
        return lines
    }

    private func fade(_ color: Color) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0), location: 0),
                .init(color: color, location: 0.2),
                .init(color: color, location: 0.8),
                .init(color: color.opacity(0), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    @ChartContentBuilder private var offworldContent: some ChartContent {
        // Thresholds: a thin hairline with a soft halo, fading toward both edges.
        ForEach(thresholdLines, id: \.value) { line in
            RuleMark(y: .value("Threshold", line.value))
                .foregroundStyle(fade(line.color).opacity(0.3))
                .lineStyle(StrokeStyle(lineWidth: 4))
            RuleMark(y: .value("Threshold", line.value))
                .foregroundStyle(fade(line.color))
                .lineStyle(StrokeStyle(lineWidth: 0.75))
        }

        if state.showForecast {
            if state.isForecastCone {
                // The forecast range as a soft violet band that fades toward the far end, and a centre line
                // from cyan through magenta to sunset.
                let points = forecastConePoints
                let layers: [(Double, Double, Double)] = [(1, 0.17, 0.08), (0.55, 0.07, 0.03)]
                ForEach(Array(layers.enumerated()), id: \.offset) { layerIndex, layer in
                    ForEach(points) { pt in
                        let middle = (pt.min + pt.max) / 2
                        let half = (pt.max - pt.min) / 2 * layer.0
                        AreaMark(
                            x: .value("Time", pt.date),
                            yStart: .value("Min", middle - half),
                            yEnd: .value("Max", middle + half),
                            series: .value("Forecast", "cone-\(layerIndex)")
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    WatchOffworldTheme.violet.opacity(layer.1),
                                    WatchOffworldTheme.violet.opacity(layer.2)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .interpolationMethod(.catmullRom)
                    }
                }
                ForEach(points) { pt in
                    LineMark(
                        x: .value("Time", pt.date),
                        y: .value("Value", (pt.min + pt.max) / 2),
                        series: .value("Forecast", "cone-middle")
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                WatchOffworldTheme.cyan.opacity(0.85),
                                WatchOffworldTheme.magenta.opacity(0.7),
                                WatchOffworldTheme.sunset.opacity(0.5)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .lineStyle(StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.catmullRom)
                }
            } else {
                // The oref curves in violet (IOB), gold (COB), chrome (UAM) and pink (ZT), each with a halo.
                ForEach(forecastLinePoints) { pt in
                    let color = WatchOffworldTheme.forecastLineColor(type: pt.type)
                    LineMark(
                        x: .value("Time", pt.date),
                        y: .value("Value", pt.value),
                        series: .value("Type", "glow-" + pt.type)
                    )
                    .foregroundStyle(color.opacity(0.18))
                    .lineStyle(StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    LineMark(
                        x: .value("Time", pt.date),
                        y: .value("Value", pt.value),
                        series: .value("Type", pt.type)
                    )
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
        }

        // Glucose: a glowing line through consecutive readings, coloured by range; lone readings stay dots.
        let trace = Self.trace(filteredValues)
        ForEach(trace.runs) { run in
            ForEach(run.points) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Glucose", point.glucose),
                    series: .value("Run", "glow-\(run.id)")
                )
                .foregroundStyle(run.color.opacity(0.16))
                .lineStyle(StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            ForEach(run.points) { point in
                LineMark(
                    x: .value("Time", point.date),
                    y: .value("Glucose", point.glucose),
                    series: .value("Run", "line-\(run.id)")
                )
                .foregroundStyle(run.color)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        ForEach(trace.dots) { point in
            PointMark(
                x: .value("Time", point.date),
                y: .value("Glucose", point.glucose)
            )
            .foregroundStyle(point.color)
            .symbolSize(glucosePointSize)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if filteredValues.isEmpty {
                Text("No glucose readings.").font(.headline)
                Text("Check phone and CGM connectivity.").font(.caption)
            } else {
                Chart {
                    if theme {
                        offworldContent
                    } else {
                        ForEach(filteredValues, id: \.date) { reading in
                            PointMark(
                                x: .value("Time", reading.date),
                                y: .value("Glucose", reading.glucose)
                            )
                            .foregroundStyle(reading.color)
                            .symbolSize(glucosePointSize)
                        }

                        if state.showForecast {
                            if state.isForecastCone {
                                ForEach(forecastConePoints) { pt in
                                    AreaMark(
                                        x: .value("Time", pt.date),
                                        yStart: .value("Min", pt.min),
                                        yEnd: .value("Max", pt.max)
                                    )
                                    .foregroundStyle(Color.insulin.opacity(0.3))
                                }
                            } else {
                                ForEach(forecastLinePoints) { pt in
                                    LineMark(
                                        x: .value("Time", pt.date),
                                        y: .value("Value", pt.value),
                                        series: .value("Type", pt.type)
                                    )
                                    .foregroundStyle(by: .value("Type", pt.type))
                                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                                }
                            }
                        }
                    }
                }
                .chartForegroundStyleScale([
                    "iob": Color.insulin,
                    "zt": Color.ZT,
                    "cob": Color.loopYellow,
                    "uam": Color.UAM
                ])
                .chartLegend(.hidden)
                .chartXAxis(.hidden)
                .chartXScale(domain: xAxisDomain)
                .chartYAxisLabel(alignment: .topLeading) {
                    Text("\(timeWindow.rawValue) h")
                        .font(theme ? WatchOffworldTheme.heading(10) : .caption2)
                        .foregroundStyle(theme ? AnyShapeStyle(WatchOffworldTheme.gold) : AnyShapeStyle(.secondary))
                        // Off-world: this copy only holds the label's place; the visible one is the overlay
                        // below, outside the chart, where the glitch reveal has a stable view to live in.
                        .opacity(theme ? 0 : 1)
                }
                .chartYAxis {
                    AxisMarks(position: .trailing, values: yAxisValues) { value in
                        // Off-world: solid, very faint cyan grid lines and small monospaced chrome labels,
                        // as on the phone.
                        AxisGridLine(stroke: theme ? .init(lineWidth: 0.5) : .init(lineWidth: 0.65, dash: [2, 3]))
                            .foregroundStyle(theme ? WatchOffworldTheme.cyan.opacity(0.09) : Color.white.opacity(0.25))

                        AxisValueLabel {
                            if let glucose = value.as(Double.self) {
                                Text(formattedYAxisLabel(for: glucose))
                                    .font(theme ? .system(size: 10, weight: .semibold, design: .monospaced) : .caption2)
                                    .foregroundStyle(
                                        theme ? AnyShapeStyle(WatchOffworldTheme.chrome.opacity(0.7))
                                            : AnyShapeStyle(.secondary)
                                    )
                            }
                        }
                    }
                }
                .chartYScale(domain: yAxisDomain)
                .chartPlotStyle { plotContent in
                    plotContent
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.clear)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .chartOverlay { proxy in
                    // Off-world: the newest reading as a dot with a slow beat. Decoration; takes no touches.
                    GeometryReader { geometry in
                        if theme, let last = filteredValues.last, let frame = proxy.plotFrame,
                           let position = proxy.position(for: (x: last.date, y: last.glucose))
                        {
                            WatchOffworldBeat(color: last.color, onScreen: motion)
                                .position(
                                    x: geometry[frame].origin.x + position.x,
                                    y: geometry[frame].origin.y + position.y
                                )
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if theme {
                        Text("\(timeWindow.rawValue) h")
                            .font(WatchOffworldTheme.heading(10))
                            .foregroundStyle(WatchOffworldTheme.gold)
                            .watchOffworldGlitch(trigger: glitchTick, active: true, onScreen: motion)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxHeight: .infinity)
                // Off-world: a soft scan bar behind the marks, and the chart on a rounded navy card.
                .background { if theme { WatchOffworldSweep(onScreen: motion, vertical: true) } }
                .watchOffworldCard(active: theme, cornerRadius: 12, horizontal: 6, vertical: 5)
            }
        }
        .padding(.horizontal, 6)
        .onTapGesture {
            withAnimation {
                timeWindow = timeWindow.next
            }
        }
    }
}
