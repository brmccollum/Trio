import CoreText
import SwiftUI
import UIKit

// Shared by the app target and the widget extension (LiveActivityExtension).
// Display only: these views draw a `LiveActivityAttributes.ContentState` and nothing else.
//
// The Off-world look of the Live Activity (lock screen and Dynamic Island), in the visual language of the
// watch reskin: cyan glucose, violet insulin, gold carbs, chrome readouts, brass frames with cut corners,
// a glowing line for the trace. The extension uses these only while `ContentState.offworld` is true; the
// app compiles them so a simulator-only preview screen can show the same drawing (`BaysylDebug`).
//
// Render cost is a hard limit here (the extension has been reported for CPU use): the chart is a fixed
// handful of stroked paths however many readings there are, the only blur is the one shadow behind the
// glucose number, and formatters are made once. The only motion is the system's own transition when an
// update arrives (numbers roll to their new value); nothing is drawn or pushed between updates.

enum OffworldLive {
    typealias State = LiveActivityAttributes.ContentState

    // MARK: - Palette (same values as `OffworldTheme.Swatch`; tested)

    enum Hex {
        static let background: UInt32 = 0x06080C
        static let backgroundLift: UInt32 = 0x0A0F15
        static let panel: UInt32 = 0x0C1218
        static let panelRaised: UInt32 = 0x141C24
        static let gold: UInt32 = 0xD9B45A
        static let silver: UInt32 = 0xD6DCE2
        static let brass: UInt32 = 0x6B5326
        static let copper: UInt32 = 0xC8793A
        static let ink: UInt32 = 0xF4E7C6
        static let muted: UInt32 = 0xA8946A
        static let cyan: UInt32 = 0x2EF2FF
        static let amber: UInt32 = 0xFFB000
        static let pink: UInt32 = 0xFF3D7F
        static let mint: UInt32 = 0x7DFFB2
        static let violet: UInt32 = 0xB56BFF
        static let carbGold: UInt32 = 0xFFC23A
        static let magenta: UInt32 = 0xFF3DF0
        static let sunset: UInt32 = 0xFF7A3A
        static let chrome: UInt32 = 0xD9E2EA
    }

    static let background = color(Hex.background)
    static let backgroundLift = color(Hex.backgroundLift)
    static let panel = color(Hex.panel)
    static let panelRaised = color(Hex.panelRaised)
    /// The thin lighter edge of a card (the watch's card border).
    static let panelBorder = color(0x2C3A4A)
    static let gold = color(Hex.gold)
    static let silver = color(Hex.silver)
    static let brass = color(Hex.brass)
    static let copper = color(Hex.copper)
    static let ink = color(Hex.ink)
    static let muted = color(Hex.muted)
    static let cyan = color(Hex.cyan)
    static let amber = color(Hex.amber)
    static let pink = color(Hex.pink)
    static let mint = color(Hex.mint)
    static let violet = color(Hex.violet)
    static let carbGold = color(Hex.carbGold)
    static let magenta = color(Hex.magenta)
    static let sunset = color(Hex.sunset)
    static let chrome = color(Hex.chrome)
    /// The stock static-scheme low colour. Low is this red with or without the theme.
    static let low = Color(hue: 0, saturation: 0.6, brightness: 0.9)

    static func color(_ hex: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// Brass to copper and back, for frames (the watch's HUD frame).
    static let frameStroke = LinearGradient(
        colors: [gold, copper, brass, copper, gold],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static func color(_ band: TrioLiveChart.Band) -> Color {
        switch band {
        case .low: return low
        case .inRange: return cyan
        case .high: return amber
        }
    }

    /// Pod markers: brass for the change behind us, amber for 72 hours, the low red for the hard stop.
    static func podColor(_ kind: PodTimeline.Kind) -> Color {
        switch kind {
        case .changed: return gold
        case .expires: return amber
        case .ends: return low
        }
    }

    /// Line colour of one oref forecast curve, as on the phone and the watch.
    static func forecastColor(type: String) -> Color {
        switch type {
        case "iob": return violet
        case "cob": return carbGold
        case "uam": return chrome
        case "zt": return pink
        default: return muted
        }
    }

    // MARK: - Values

    static func double(_ value: Decimal) -> Double {
        NSDecimalNumber(decimal: value).doubleValue
    }

    /// Band of the current reading against the user's own low and high, or nil when there is no number.
    /// `bg` is in the display unit; the thresholds are mg/dL.
    static func band(_ state: State) -> TrioLiveChart.Band? {
        // `Double`, not `Decimal(string:)`: the latter reads "--" (no reading) as a number.
        guard let value = Double(state.bg.replacingOccurrences(of: ",", with: ".")) else { return nil }
        let scale = state.unit == "mg/dL" ? 1 : 0.0555
        return TrioLiveChart.band(
            value,
            low: (double(state.lowGlucose) * scale * 10).rounded() / 10,
            high: (double(state.highGlucose) * scale * 10).rounded() / 10
        )
    }

    /// Colour of the current reading: its band colour, warm white when there is no number.
    static func numberColor(_ state: State) -> Color {
        band(state).map { color($0) } ?? ink
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let insulinFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    /// "10:04 PM", or "--" when there is no time. Same text as the stock label.
    static func time(_ date: Date?) -> String {
        date.map { timeFormatter.string(from: $0) } ?? "--"
    }

    /// Insulin with at most one decimal. Same text as the stock labels.
    static func insulin(_ value: Decimal) -> String {
        insulinFormatter.string(from: value as NSNumber) ?? "--"
    }

    /// A threshold as the user reads it ("180" or "10.0").
    static func threshold(_ mgdL: Decimal, unit: String) -> String {
        unit == "mg/dL"
            ? String(Int(double(mgdL).rounded()))
            : String(format: "%.1f", (double(mgdL) * 0.0555 * 10).rounded() / 10)
    }

    // MARK: - Type

    /// Orbitron (SIL Open Font License 1.1) is bundled in the app and in the extension and listed under
    /// UIAppFonts. Also registered here in case the plist entry was not picked up.
    private static let orbitronAvailable: Bool = {
        let family = "Orbitron"
        if UIFont.fontNames(forFamilyName: family).isEmpty,
           let url = Bundle.main.url(forResource: "Orbitron-Variable", withExtension: "ttf")
        {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return !UIFont.fontNames(forFamilyName: family).isEmpty
    }()

    /// The big-number face: Orbitron Black, or SF Expanded Black when the font could not be loaded.
    static func display(size: CGFloat) -> Font {
        orbitronAvailable
            ? Font.custom("Orbitron", fixedSize: size).weight(.black)
            : Font.system(size: size, weight: .black).width(.expanded)
    }

    /// Wide small capitals for labels ("IOB", "UPDATED").
    static func label(_ size: CGFloat = 9.5) -> Font {
        .system(size: size, weight: .bold).width(.expanded)
    }

    /// Fixed-width figures for readouts.
    static func digits(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }
}

extension TrioLiveChart.Input {
    /// What the themed chart draws for one content state. Everything in mg/dL.
    init(state: OffworldLive.State, now: Date, small: Bool) {
        let detail = state.detailedViewState
        var bars: [TrioLiveChart.Bar] = []
        if detail.isOverrideActive {
            // Same rule as the stock chart: an override with no end is drawn two hours ahead.
            let minutes = OffworldLive.double(detail.overrideDuration)
            bars.append(TrioLiveChart.Bar(
                kind: .override,
                start: detail.overrideDate,
                end: minutes == 0 ? now.addingTimeInterval(7200) : detail.overrideDate.addingTimeInterval(minutes * 60),
                mgdL: OffworldLive.double(detail.overrideTarget)
            ))
        }
        if detail.isTempTargetActive {
            bars.append(TrioLiveChart.Bar(
                kind: .tempTarget,
                start: detail.tempTargetDate,
                end: detail.tempTargetDate.addingTimeInterval(OffworldLive.double(detail.tempTargetDuration) * 60),
                mgdL: OffworldLive.double(detail.tempTargetTarget)
            ))
        }
        let lines = detail.forecastDisplayType == "lines"
        self.init(
            readings: detail.chart.map { TrioLiveChart.Reading(date: $0.date, mgdL: OffworldLive.double($0.value)) },
            low: OffworldLive.double(state.lowGlucose),
            high: OffworldLive.double(state.highGlucose),
            target: OffworldLive.double(state.target),
            now: now,
            small: small,
            forecastAnchor: state.date,
            coneMin: lines ? [] : detail.minForecast.map(Double.init),
            coneMax: lines ? [] : detail.maxForecast.map(Double.init),
            forecastLines: lines
                ? detail.forecastLines.map { TrioLiveChart.ForecastLine(type: $0.type, values: $0.values.map(Double.init)) }
                : [],
            bars: bars,
            podExpiresAt: state.podExpiresAt
        )
    }
}

// MARK: - Shapes

/// A rectangle with the top-leading and bottom-trailing corners cut off (the watch's HUD frame).
struct OffworldLiveCutShape: InsettableShape {
    var cut: CGFloat = 6
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let c = min(cut, min(r.width, r.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: r.minX + c, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        path.addLine(to: CGPoint(x: r.maxX - c, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> OffworldLiveCutShape {
        OffworldLiveCutShape(cut: cut, inset: inset + amount)
    }
}

/// One to three arrowheads pointing along the trend, in the reading's colour (the watch's pointer).
/// A direction that is not an arrow ("↔︎") is shown as the text it came as.
struct OffworldLiveTrend: View {
    let direction: String?
    let color: Color
    var size: CGFloat = 11

    private struct Head: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }

    var body: some View {
        if let trend = TrioLiveChart.trend(from: direction) {
            // Longer than tall, so the tip is the sharpest corner and the direction reads at a glance.
            HStack(spacing: -size * 0.5) {
                ForEach(0 ..< trend.count, id: \.self) { _ in
                    Head().fill(color).frame(width: size, height: size * 0.76)
                }
            }
            .rotationEffect(.degrees(trend.degrees))
            .frame(width: size * 1.25, height: size * 1.25)
            .accessibilityLabel(Text(verbatim: direction ?? ""))
        } else if let direction {
            Text(verbatim: direction)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(color)
        }
    }
}

// MARK: - Chart

/// The glucose trace as a glowing line coloured by range, with the high and low hairlines, the target,
/// the forecast and any running override or temp target. A fixed number of paths, no Swift Charts.
struct OffworldLiveChart: View {
    let state: OffworldLive.State
    var small = false
    var now = Date()

    private static let line = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
    private static let halo = StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)

    private static func fade(_ color: Color) -> LinearGradient {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0), location: 0),
                .init(color: color, location: 0.12),
                .init(color: color, location: 0.88),
                .init(color: color.opacity(0), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private static func polyline(_ groups: [[CGPoint]]) -> Path {
        var path = Path()
        for points in groups where points.count > 1 {
            path.move(to: points[0])
            for point in points.dropFirst() { path.addLine(to: point) }
        }
        return path
    }

    private static func horizontal(_ y: CGFloat, width: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: width, y: y))
        return path
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        GeometryReader { geometry in
            let size = geometry.size
            let layout = TrioLiveChart.layout(TrioLiveChart.Input(state: state, now: now, small: small), size: size)
            ZStack(alignment: .topLeading) {
                // Faint cyan grid: one line per hour.
                Path { path in
                    for x in layout.hourXs {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                    }
                }
                .stroke(OffworldLive.cyan.opacity(0.09), lineWidth: 0.5)

                // Target: a thin mint line.
                Self.horizontal(layout.targetY, width: size.width)
                    .stroke(OffworldLive.mint.opacity(0.45), lineWidth: 1)

                // Thresholds: a hairline with a soft halo, fading toward both edges.
                threshold(layout.highY, color: OffworldLive.amber, width: size.width)
                threshold(layout.lowY, color: OffworldLive.low, width: size.width)

                // A running override (violet) or temp target (mint), at its target.
                ForEach(Array(layout.bars.enumerated()), id: \.offset) { _, bar in
                    Self.polyline([[bar.start, bar.end]])
                        .stroke(
                            (bar.kind == .override ? OffworldLive.violet : OffworldLive.mint).opacity(0.5),
                            style: StrokeStyle(lineWidth: 6, lineCap: .round)
                        )
                }

                forecast(layout)

                // The pod's life, when one of its times is on the chart: a dashed rule with a small label.
                ForEach(Array(layout.pod.enumerated()), id: \.offset) { _, marker in
                    let tint = OffworldLive.podColor(marker.kind)
                    Path { path in
                        path.move(to: CGPoint(x: marker.x, y: 0))
                        path.addLine(to: CGPoint(x: marker.x, y: size.height))
                    }
                    .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    Text(verbatim: marker.kind.label)
                        .font(.system(size: 7, weight: .bold).width(.expanded))
                        .foregroundStyle(tint)
                        .fixedSize()
                        .position(
                            x: min(max(marker.x + (marker.x > size.width - 60 ? -30 : 30), 30), size.width - 30),
                            y: size.height - 7
                        )
                }

                // Glucose: one halo and one line per band colour, however many readings there are.
                ForEach([TrioLiveChart.Band.inRange, .high, .low], id: \.self) { band in
                    let groups = layout.strokes.filter { $0.band == band }.map(\.points)
                    if !groups.isEmpty {
                        let path = Self.polyline(groups)
                        path.stroke(OffworldLive.color(band).opacity(0.18), style: Self.halo)
                        path.stroke(OffworldLive.color(band), style: Self.line)
                    }
                    let dots = layout.dots.filter { $0.band == band }
                    if !dots.isEmpty {
                        Path { path in
                            for dot in dots {
                                path.addEllipse(in: CGRect(x: dot.point.x - 1.75, y: dot.point.y - 1.75, width: 3.5, height: 3.5))
                            }
                        }
                        .fill(OffworldLive.color(band))
                    }
                }

                // The newest reading.
                if let last = layout.last {
                    Circle().fill(OffworldLive.color(last.band).opacity(0.28))
                        .frame(width: 13, height: 13)
                        .position(last.point)
                    Circle().fill(OffworldLive.color(last.band))
                        .overlay(Circle().strokeBorder(OffworldLive.background, lineWidth: 1))
                        .frame(width: 7, height: 7)
                        .position(last.point)
                }

                // Small chrome readouts for the two thresholds.
                label(OffworldLive.threshold(state.highGlucose, unit: state.unit), y: layout.highY - 6, size: size)
                label(OffworldLive.threshold(state.lowGlucose, unit: state.unit), y: layout.lowY + 6, size: size)
            }
        }
        .background(shape.fill(OffworldLive.panelRaised))
        .clipShape(shape)
        .overlay(shape.strokeBorder(OffworldLive.panelBorder, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            // In the pod's last two hours (and until it stops): when to change it, as a small tag.
            if let chip = PodTimeline.chip(expiresAt: state.podExpiresAt, now: now) {
                OffworldLivePodChip(chip: chip).padding(5)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func threshold(_ y: CGFloat, color: Color, width: CGFloat) -> some View {
        let path = Self.horizontal(y, width: width)
        path.stroke(Self.fade(color).opacity(0.28), lineWidth: 4)
        path.stroke(Self.fade(color), lineWidth: 0.75)
    }

    @ViewBuilder private func forecast(_ layout: TrioLiveChart.Layout) -> some View {
        if layout.cone.count > 2 {
            // The forecast range as a soft violet band that fades toward the far end, and a centre line
            // from cyan through magenta to sunset.
            Path { path in
                path.addLines(layout.cone)
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [OffworldLive.violet.opacity(0.26), OffworldLive.violet.opacity(0.10)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            Self.polyline([layout.coneMiddle])
                .stroke(
                    LinearGradient(
                        colors: [
                            OffworldLive.cyan.opacity(0.85),
                            OffworldLive.magenta.opacity(0.7),
                            OffworldLive.sunset.opacity(0.5)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                )
        }
        ForEach(layout.forecastLines, id: \.type) { line in
            Self.polyline([line.points])
                .stroke(
                    OffworldLive.forecastColor(type: line.type),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
        }
    }

    private func label(_ text: String, y: CGFloat, size: CGSize) -> some View {
        Text(verbatim: text)
            .font(.system(size: 8, weight: .semibold, design: .monospaced))
            .foregroundStyle(OffworldLive.chrome.opacity(0.7))
            .fixedSize()
            .position(x: 13, y: min(max(y, 6), size.height - 6))
    }
}

/// "POD 12:05 AM" in the pod's last two hours; "POD ENDS 8:05 AM" once it is past 72 hours.
struct OffworldLivePodChip: View {
    let chip: PodTimeline.Chip

    var body: some View {
        let (text, tint): (String, Color) = {
            switch chip {
            case let .expires(date): return ("POD " + OffworldLive.time(date), OffworldLive.amber)
            case let .ends(date): return ("POD ENDS " + OffworldLive.time(date), OffworldLive.low)
            }
        }()
        Text(verbatim: text)
            .font(.system(size: 9, weight: .bold).width(.expanded))
            .foregroundStyle(OffworldLive.background)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(OffworldLiveCutShape(cut: 4).fill(tint))
    }
}

// MARK: - Pieces

/// The glucose number in the hero face, in its band colour, with one soft shadow as its glow.
///
/// "Glitch" look, within what a Live Activity allows. At rest: two faint copies of the digits, pulled a
/// point apart (pink to the left, cyan to the right; violet when the number itself is cyan), drawn behind
/// the number. Still, no blur, two extra text layers. On an update: the system animates the change itself
/// (`contentTransition(.numericText())`, digits roll to the new value, the ghosts with them). Nothing here
/// runs between updates: a Live Activity cannot animate on its own, and no timer or extra push fakes it.
struct OffworldLiveNumber: View {
    let state: OffworldLive.State
    let isStale: Bool
    let color: Color
    var size: CGFloat = 26
    /// The compact island is too small for the ghosts and the glow.
    var plain = false

    private func digits(_ tint: Color) -> some View {
        Text(verbatim: state.bg)
            .font(OffworldLive.display(size: size))
            .foregroundStyle(tint)
            .contentTransition(.numericText())
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    var body: some View {
        let split = max(1, size * 0.05)
        digits(isStale ? OffworldLive.muted : color)
            .strikethrough(isStale, pattern: .solid, color: .red.opacity(0.6))
            .shadow(color: isStale || plain ? .clear : color.opacity(0.55), radius: 5)
            .background {
                if !isStale, !plain {
                    digits(OffworldLive.pink.opacity(0.6)).offset(x: -split)
                    digits((color == OffworldLive.cyan ? OffworldLive.violet : OffworldLive.cyan).opacity(0.6))
                        .offset(x: split)
                }
            }
    }
}

/// The change since the previous reading, in warm white with fixed-width figures.
struct OffworldLiveDelta: View {
    let state: OffworldLive.State
    let isStale: Bool
    var size: CGFloat = 14

    var body: some View {
        Text(verbatim: state.change.isEmpty ? "--" : state.change.trimmingCharacters(in: .whitespaces))
            .font(OffworldLive.digits(size, weight: .semibold))
            .foregroundStyle(isStale ? OffworldLive.muted : OffworldLive.ink)
            .contentTransition(.numericText())
            .strikethrough(isStale && !state.change.isEmpty, pattern: .solid, color: .red.opacity(0.6))
            .lineLimit(1)
    }
}

/// Red "LOW" tag beside the number while the reading is at or below the user's low.
struct OffworldLiveLowTag: View {
    let state: OffworldLive.State

    var body: some View {
        if OffworldLive.band(state) == .low {
            Text(verbatim: "LOW")
                .font(.system(size: 12, weight: .heavy).width(.expanded))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(OffworldLive.low))
                .accessibilityLabel(Text(verbatim: "Low glucose"))
        }
    }
}

/// A value with its small glyph over a wide label, in a HUD frame with cut corners (IOB, COB, TDD).
struct OffworldLiveReadout: View {
    let symbol: String?
    let value: String
    let unit: String
    let label: String
    let color: Color
    let isStale: Bool

    var body: some View {
        let tint = isStale ? OffworldLive.muted : color
        VStack(spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(tint)
                }
                Text(verbatim: value)
                    .font(OffworldLive.digits(18))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
                    .strikethrough(isStale, pattern: .solid, color: .red.opacity(0.6))
                Text(verbatim: unit)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint.opacity(0.8))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Text(verbatim: label)
                .font(OffworldLive.label())
                .foregroundStyle(OffworldLive.muted)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(
            OffworldLiveCutShape()
                .fill(OffworldLive.panelRaised.opacity(0.7))
                .overlay(OffworldLiveCutShape().strokeBorder(OffworldLive.frameStroke, lineWidth: 1))
        )
    }
}

/// When the loop last decided, in chrome over its label.
struct OffworldLiveUpdated: View {
    let state: OffworldLive.State
    let isStale: Bool
    /// One line ("UPDATED 10:04 PM") instead of the time over the label.
    var inline = false

    var body: some View {
        let time = Text(verbatim: OffworldLive.time(state.date))
            .font(OffworldLive.digits(inline ? 12 : 15, weight: .semibold))
            .foregroundStyle(isStale ? Color.red.opacity(0.7) : OffworldLive.chrome)
            .strikethrough(isStale, pattern: .solid, color: .red.opacity(0.6))
        let label = Text(verbatim: "UPDATED")
            .font(OffworldLive.label(inline ? 9 : 9.5))
            .foregroundStyle(OffworldLive.muted)
        if inline {
            HStack(spacing: 5) {
                label
                time
            }
            .lineLimit(1)
        } else {
            VStack(spacing: 2) {
                time
                label
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}

/// Name of a running override or temp target, as a small tag with cut corners.
private struct OffworldLiveTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(OffworldLive.background)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(OffworldLiveCutShape(cut: 4).fill(color.opacity(0.9)))
    }
}

// MARK: - Lock screen

/// The detailed lock-screen layout: the chart over the row of items the user chose, in their order.
struct OffworldLiveDetailedView: View {
    let state: OffworldLive.State
    let isStale: Bool
    /// Colour of the glucose number (its band colour, or the user's gradient with the dynamic scheme).
    let numberColor: Color

    var body: some View {
        let detail = state.detailedViewState
        VStack(spacing: 8) {
            OffworldLiveChart(state: state)
                .frame(height: 76)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 4) {
                        if detail.isOverrideActive {
                            OffworldLiveTag(text: detail.overrideName, color: OffworldLive.violet)
                        }
                        if detail.isTempTargetActive {
                            OffworldLiveTag(text: detail.tempTargetName, color: OffworldLive.mint)
                        }
                    }
                    .padding(5)
                }

            if detail.widgetItems.contains(where: { $0 != .empty }) {
                HStack(spacing: 8) {
                    ForEach(Array(detail.widgetItems.enumerated()), id: \.offset) { _, item in
                        cell(item)
                    }
                }
            }
        }
    }

    @ViewBuilder private func cell(_ item: LiveActivityAttributes.LiveActivityItem) -> some View {
        let detail = state.detailedViewState
        switch item {
        case .currentGlucose:
            VStack(spacing: 0) {
                OffworldLiveNumber(state: state, isStale: isStale, color: numberColor, size: 24)
                HStack(spacing: 4) {
                    OffworldLiveDelta(state: state, isStale: isStale, size: 13)
                    if !isStale {
                        OffworldLiveTrend(direction: state.direction, color: numberColor, size: 10)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        case .currentGlucoseLarge:
            HStack(spacing: 4) {
                OffworldLiveNumber(state: state, isStale: isStale, color: numberColor, size: 28)
                OffworldLiveTrend(direction: state.direction, color: isStale ? OffworldLive.muted : numberColor, size: 13)
            }
            .frame(maxWidth: .infinity)
        case .iob:
            OffworldLiveReadout(
                symbol: "syringe.fill",
                value: OffworldLive.insulin(detail.iob),
                unit: String(localized: "U", comment: "Insulin unit"),
                label: "IOB",
                color: OffworldLive.violet,
                isStale: isStale
            )
        case .cob:
            OffworldLiveReadout(
                symbol: "fork.knife",
                value: "\(detail.cob)",
                unit: String(localized: "g", comment: "gram of carbs"),
                label: "COB",
                color: OffworldLive.carbGold,
                isStale: isStale
            )
        case .totalDailyDose:
            OffworldLiveReadout(
                symbol: nil,
                value: OffworldLive.insulin(detail.tdd),
                unit: String(localized: "U", comment: "Insulin unit"),
                label: "TDD",
                color: OffworldLive.ink,
                isStale: isStale
            )
        case .updatedLabel:
            OffworldLiveUpdated(state: state, isStale: isStale)
                .frame(maxWidth: .infinity)
        case .empty:
            Color.clear.frame(width: 50, height: 1)
        }
    }
}

/// The simple lock-screen layout: number and trend, the change, and when it was updated.
struct OffworldLiveSimpleView: View {
    let state: OffworldLive.State
    let isStale: Bool
    let numberColor: Color

    var body: some View {
        HStack(spacing: 8) {
            OffworldLiveNumber(state: state, isStale: isStale, color: numberColor, size: 34)
            OffworldLiveTrend(direction: state.direction, color: isStale ? OffworldLive.muted : numberColor, size: 16)
            OffworldLiveLowTag(state: state)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 5) {
                OffworldLiveDelta(state: state, isStale: isStale, size: 19)
                OffworldLiveUpdated(state: state, isStale: isStale, inline: true)
            }
        }
    }
}

/// The surface of the lock-screen Live Activity: near-black fill and a thin brass frame that turns solid
/// red while the reading is low. `shape` is the container's own shape.
struct OffworldLiveSurface<Frame: InsettableShape>: ViewModifier {
    let state: OffworldLive.State
    let shape: Frame
    var padding: CGFloat = 12

    func body(content: Content) -> some View {
        let low = OffworldLive.band(state) == .low
        content
            .padding(.all, padding)
            .frame(minHeight: 0, maxHeight: .infinity)
            .foregroundStyle(OffworldLive.ink)
            .background(
                LinearGradient(
                    colors: [OffworldLive.backgroundLift, OffworldLive.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                shape
                    .strokeBorder(
                        low ? AnyShapeStyle(OffworldLive.low) : AnyShapeStyle(OffworldLive.frameStroke),
                        lineWidth: low ? 2.5 : 1.5
                    )
                    .allowsHitTesting(false)
            )
            // Primary and secondary text must read as light on the dark surface in either system appearance.
            .environment(\.colorScheme, .dark)
    }
}

// MARK: - Dynamic Island

/// The Dynamic Island's own regions. The island is always black, so the theme here is the type, the
/// colours and the glyphs.
enum OffworldLiveIsland {
    struct ExpandedLeading: View {
        let state: OffworldLive.State
        let isStale: Bool
        let numberColor: Color

        var body: some View {
            HStack(spacing: 4) {
                OffworldLiveNumber(state: state, isStale: isStale, color: numberColor, size: 22)
                OffworldLiveTrend(direction: state.direction, color: isStale ? OffworldLive.muted : numberColor, size: 12)
            }
            .padding(.leading, 5)
        }
    }

    struct ExpandedTrailing: View {
        let state: OffworldLive.State
        let isStale: Bool

        var body: some View {
            OffworldLiveDelta(state: state, isStale: isStale, size: 20)
                .padding(.trailing, 5)
        }
    }

    struct ExpandedCenter: View {
        let state: OffworldLive.State
        let isStale: Bool

        var body: some View {
            OffworldLiveUpdated(state: state, isStale: isStale, inline: true)
        }
    }

    struct CompactLeading: View {
        let state: OffworldLive.State
        let isStale: Bool
        let numberColor: Color

        var body: some View {
            HStack(spacing: 2) {
                OffworldLiveNumber(state: state, isStale: isStale, color: numberColor, size: 14, plain: true)
                OffworldLiveTrend(direction: state.direction, color: isStale ? OffworldLive.muted : numberColor, size: 9)
            }
            .padding(.leading, 4)
        }
    }

    struct CompactTrailing: View {
        let state: OffworldLive.State
        let isStale: Bool

        var body: some View {
            OffworldLiveDelta(state: state, isStale: isStale, size: 14)
                .padding(.trailing, 4)
        }
    }
}
