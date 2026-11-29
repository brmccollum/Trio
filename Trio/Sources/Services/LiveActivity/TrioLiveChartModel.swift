import CoreGraphics
import Foundation

// Shared by the app target and the widget extension (LiveActivityExtension). Foundation and CoreGraphics only.
// Display only: nothing here is read by the algorithm, the pump, the CGM or Nightscout code.

/// Geometry of the Off-world Live Activity chart, worked out once per drawing as plain points.
///
/// The stock chart is a Swift Charts view with one mark (and one shadow) per reading. The themed chart
/// is a handful of stroked paths instead; this type turns the readings into those paths' points, so the
/// rule is in one place and can be tested without a view. All values are mg/dL: positions do not depend
/// on the display unit.
enum TrioLiveChart {
    enum Band: Equatable {
        case low
        case inRange
        case high
    }

    struct Reading: Equatable {
        let date: Date
        let mgdL: Double
    }

    /// One oref forecast curve ("iob", "cob", "uam", "zt"), 5 minutes between values.
    struct ForecastLine: Equatable {
        let type: String
        let values: [Double]
    }

    /// A running override or temp target, drawn as a short bar at its target.
    struct Bar: Equatable {
        enum Kind: Equatable {
            case override
            case tempTarget
        }

        let kind: Kind
        let start: Date
        let end: Date
        let mgdL: Double
    }

    struct Input: Equatable {
        /// Any order; sorted and thinned here.
        var readings: [Reading]
        var low: Double
        var high: Double
        var target: Double
        var now: Date
        /// The Smart Stack (watch) size: three hours instead of six, and a lower ceiling.
        var small: Bool = false
        /// Time of the first forecast value.
        var forecastAnchor: Date?
        var coneMin: [Double] = []
        var coneMax: [Double] = []
        var forecastLines: [ForecastLine] = []
        var bars: [Bar] = []
        /// The Omnipod's 72-hour mark, when there is one.
        var podExpiresAt: Date?
    }

    /// One unbroken stretch of line in one band colour.
    struct Stroke: Equatable {
        let band: Band
        let points: [CGPoint]
    }

    struct Dot: Equatable {
        let band: Band
        let point: CGPoint
    }

    struct PlacedLine: Equatable {
        let type: String
        let points: [CGPoint]
    }

    struct PlacedBar: Equatable {
        let kind: Bar.Kind
        let start: CGPoint
        let end: CGPoint
    }

    struct Layout: Equatable {
        var lowY: CGFloat = 0
        var highY: CGFloat = 0
        var targetY: CGFloat = 0
        /// One x per whole hour inside the window.
        var hourXs: [CGFloat] = []
        var strokes: [Stroke] = []
        /// Readings with no neighbour close enough to join.
        var dots: [Dot] = []
        /// The newest reading.
        var last: Dot?
        /// Closed outline of the forecast range (upper edge left to right, then the lower edge back).
        var cone: [CGPoint] = []
        var coneMiddle: [CGPoint] = []
        var forecastLines: [PlacedLine] = []
        var bars: [PlacedBar] = []
        /// Pod markers inside the window (changed, 72 h, ends), with their x.
        var pod: [PlacedPod] = []
    }

    struct PlacedPod: Equatable {
        let kind: PodTimeline.Kind
        let x: CGFloat
    }

    /// Readings further apart than this are never joined by the line (same value as the phone and the watch).
    static let maxGap: TimeInterval = 11 * 60
    /// The most readings drawn. Six hours of 5-minute readings is 72; a 1-minute sensor is thinned to this.
    static let maxPoints = 96
    /// Keeps strokes clear of the panel's edge.
    static let verticalInset: CGFloat = 4

    /// Same comparisons as the stock static scheme: at or below low is low, at or above high is high.
    static func band(_ mgdL: Double, low: Double, high: Double) -> Band {
        if mgdL <= low { return .low }
        if mgdL >= high { return .high }
        return .inRange
    }

    /// Readings inside the window, oldest first, thinned evenly (always keeping the newest) to `maxPoints`.
    static func prepared(_ readings: [Reading], from start: Date, maxPoints: Int = TrioLiveChart.maxPoints) -> [Reading] {
        let window = readings.filter { $0.date >= start && $0.mgdL > 0 }.sorted { $0.date < $1.date }
        guard maxPoints > 1, window.count > maxPoints else { return window }
        let step = Double(window.count - 1) / Double(maxPoints - 1)
        return (0 ..< maxPoints).map { window[Int((Double($0) * step).rounded())] }
    }

    /// Splits readings (oldest first) into gap-free runs of one band each. A run that changes band ends on the
    /// first reading of the new band, so the line stays joined. A reading with no close neighbour is a dot.
    static func runs(
        _ readings: [Reading],
        low: Double,
        high: Double
    ) -> (runs: [(band: Band, points: [Reading])], dots: [Reading]) {
        var runs: [(band: Band, points: [Reading])] = []
        var dots: [Reading] = []
        var current: (band: Band, points: [Reading])?
        var joined = false // the current run's first point already belongs to the run before it

        func close() {
            guard let run = current else { return }
            if run.points.count > 1 {
                runs.append(run)
            } else if !joined, let only = run.points.first {
                dots.append(only)
            }
        }

        for reading in readings {
            let readingBand = band(reading.mgdL, low: low, high: high)
            if var run = current, let last = run.points.last, reading.date.timeIntervalSince(last.date) <= maxGap {
                run.points.append(reading)
                current = run
                if readingBand != run.band {
                    close()
                    current = (readingBand, [reading])
                    joined = true
                }
            } else {
                close()
                current = (readingBand, [reading])
                joined = false
            }
        }
        close()
        return (runs, dots)
    }

    /// The time window and value range, by the stock chart's rules: six hours back (three when small), on to
    /// the end of the forecast when there is one; 39 to 300 mg/dL (220 when small), wider when the data is.
    static func domain(_ input: Input, readings: [Reading]) -> (start: Date, end: Date, min: Double, max: Double) {
        let ceiling: Double = input.small ? 220 : 300
        let start = input.now.addingTimeInterval(input.small ? -3 * 3600 : -6 * 3600)
        var end = input.now.addingTimeInterval(input.small ? 300 : 0)

        let forecastCount = max(
            min(input.coneMin.count, input.coneMax.count),
            input.forecastLines.map(\.values.count).max() ?? 0
        )
        if forecastCount > 0, let anchor = input.forecastAnchor {
            end = max(end, anchor.addingTimeInterval(TimeInterval(forecastCount * 300)))
        }

        let values = readings.map(\.mgdL)
        let chartMin = values.min() ?? 39
        let chartMax = values.max() ?? ceiling
        let forecastMin = input.coneMin.min() ?? chartMin
        let forecastMax = min(input.coneMax.max() ?? chartMax, ceiling)
        return (start, end, min(chartMin, forecastMin, 39), max(chartMax, forecastMax, ceiling))
    }

    static func layout(_ input: Input, size: CGSize, timeZone: TimeZone = .current) -> Layout {
        guard size.width > 0, size.height > 2 * verticalInset else { return Layout() }

        let windowStart = input.now.addingTimeInterval(input.small ? -3 * 3600 : -6 * 3600)
        let readings = prepared(input.readings, from: windowStart)
        let domain = Self.domain(input, readings: readings)
        let span = max(domain.end.timeIntervalSince(domain.start), 1)
        let range = max(domain.max - domain.min, 1)
        let plotHeight = size.height - 2 * verticalInset

        func x(_ date: Date) -> CGFloat {
            CGFloat(date.timeIntervalSince(domain.start) / span) * size.width
        }
        func y(_ value: Double) -> CGFloat {
            let clamped = Swift.min(Swift.max(value, domain.min), domain.max)
            return verticalInset + plotHeight - CGFloat((clamped - domain.min) / range) * plotHeight
        }
        func place(_ reading: Reading) -> CGPoint { CGPoint(x: x(reading.date), y: y(reading.mgdL)) }

        var layout = Layout()
        layout.lowY = y(input.low)
        layout.highY = y(input.high)
        layout.targetY = y(input.target)

        // Whole hours of the wall clock (the offset matters only for half-hour time zones).
        let offset = TimeInterval(timeZone.secondsFromGMT(for: input.now))
        let firstHour = ((domain.start.timeIntervalSince1970 + offset) / 3600).rounded(.up) * 3600 - offset
        var hour = firstHour
        while hour < domain.end.timeIntervalSince1970, layout.hourXs.count < 24 {
            layout.hourXs.append(x(Date(timeIntervalSince1970: hour)))
            hour += 3600
        }

        let split = runs(readings, low: input.low, high: input.high)
        layout.strokes = split.runs.map { Stroke(band: $0.band, points: $0.points.map(place)) }
        layout.dots = split.dots.map { Dot(band: band($0.mgdL, low: input.low, high: input.high), point: place($0)) }
        layout.last = readings.last.map { Dot(band: band($0.mgdL, low: input.low, high: input.high), point: place($0)) }

        if let anchor = input.forecastAnchor {
            func time(_ index: Int) -> Date { anchor.addingTimeInterval(TimeInterval(index * 300)) }

            let count = min(input.coneMin.count, input.coneMax.count)
            if count > 1 {
                var upper: [CGPoint] = []
                var lower: [CGPoint] = []
                for index in 0 ..< count {
                    var low = min(input.coneMin[index], input.coneMax[index])
                    var high = max(input.coneMin[index], input.coneMax[index])
                    if low == high {
                        low -= 1
                        high += 1
                    }
                    let position = x(time(index))
                    upper.append(CGPoint(x: position, y: y(high)))
                    lower.append(CGPoint(x: position, y: y(low)))
                    layout.coneMiddle.append(CGPoint(x: position, y: (y(high) + y(low)) / 2))
                }
                layout.cone = upper + lower.reversed()
            }

            layout.forecastLines = input.forecastLines.compactMap { line in
                guard line.values.count > 1 else { return nil }
                return PlacedLine(
                    type: line.type,
                    points: line.values.enumerated().map { CGPoint(x: x(time($0.offset)), y: y($0.element)) }
                )
            }
        }

        layout.bars = input.bars.compactMap { bar in
            let start = max(bar.start, domain.start)
            let end = min(bar.end, domain.end)
            guard end > start, bar.mgdL > 0 else { return nil }
            return PlacedBar(
                kind: bar.kind,
                start: CGPoint(x: x(start), y: y(bar.mgdL)),
                end: CGPoint(x: x(end), y: y(bar.mgdL))
            )
        }
        layout.pod = PodTimeline.markers(expiresAt: input.podExpiresAt, windowStart: domain.start, windowEnd: domain.end)
            .map { PlacedPod(kind: $0.kind, x: CGFloat($0.fraction) * size.width) }
        return layout
    }

    // MARK: - Trend glyph

    struct Trend: Equatable {
        /// Degrees clockwise from pointing right: -90 is straight up, 90 straight down.
        let degrees: Double
        /// One, two or three arrowheads.
        let count: Int
    }

    /// Reads the trend arrows the app sends ("→", "↗︎", "↑↑", ...). Nil for anything else (no trend, "↔︎"),
    /// in which case the caller shows the text as it came.
    static func trend(from direction: String?) -> Trend? {
        guard let direction else { return nil }
        let arrows = direction.unicodeScalars.filter { $0.value != 0xFE0E && $0.value != 0xFE0F && $0 != " " }
        guard let first = arrows.first, arrows.allSatisfy({ $0 == first }), arrows.count <= 3 else { return nil }
        let degrees: Double
        switch first {
        case "↑": degrees = -90
        case "↗": degrees = -45
        case "→": degrees = 0
        case "↘": degrees = 45
        case "↓": degrees = 90
        default: return nil
        }
        return Trend(degrees: degrees, count: arrows.count)
    }
}
