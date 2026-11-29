import SwiftUI
import WidgetKit

// The complication's drawing, by family. Display only: every view draws a `WatchComplicationDisplay`, which
// has already applied the stale rule. Compiled into the complication extension and into the watch app
// (the app only uses it for a simulator screenshot screen in debug builds).

// MARK: - Colours

/// The Off-world accents the complication uses (same values as the watch app's `WatchOffworldTheme`).
/// Only seen in full-colour rendering; tinted and always-on faces draw everything in the face's own tint.
enum ComplicationPalette {
    static let cyan = Color(red: 0x2E / 255, green: 0xF2 / 255, blue: 0xFF / 255)
    static let gold = Color(red: 0xD9 / 255, green: 0xB4 / 255, blue: 0x5A / 255)
    static let muted = Color(red: 0xA8 / 255, green: 0x94 / 255, blue: 0x6A / 255)
}

struct ComplicationColors {
    let number: Color
    let detail: Color

    init(display: WatchComplicationDisplay, fullColor: Bool) {
        if fullColor, display.offworld {
            number = display.isStale ? ComplicationPalette.muted : ComplicationPalette.cyan
            detail = ComplicationPalette.gold
        } else {
            number = .primary
            detail = display.isStale ? .primary : .secondary
        }
    }
}

// MARK: - Family views

#if os(watchOS)
    /// Corner: the number in the corner, arrow, change and age on the curved label.
    struct TrioAccessoryCornerView: View {
        let display: WatchComplicationDisplay
        let colors: ComplicationColors

        var body: some View {
            if display.hasData {
                Text(display.glucose)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(colors.number)
                    .widgetAccentable()
                    .widgetCurvesContent()
                    .widgetLabel {
                        Text(display.detail)
                    }
            } else {
                Text("")
                    .widgetCurvesContent()
                    .widgetLabel {
                        Text("Trio")
                    }
            }
        }
    }
#endif

/// Circular: the number over the arrow and age ("→ 4m"); when stale, "--" over the age.
struct TrioAccessoryCircularView: View {
    let display: WatchComplicationDisplay
    let colors: ComplicationColors

    private var bottomLine: String {
        if display.isStale { return display.age }
        return [display.arrow, display.age].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var body: some View {
        if display.hasData {
            VStack(spacing: -1) {
                Text(display.glucose)
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .foregroundStyle(colors.number)
                    .widgetAccentable()
                Text(bottomLine)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .foregroundStyle(colors.detail)
            }
            .padding(.horizontal, 3)
        } else {
            Image("ComplicationIcon")
                .resizable()
                .widgetAccentable()
        }
    }
}

/// Rectangular: number and arrow large, then change with units, then the age.
struct TrioAccessoryRectangularView: View {
    let display: WatchComplicationDisplay
    let colors: ComplicationColors

    var body: some View {
        if display.hasData {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(display.glucose)
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .foregroundStyle(colors.number)
                        .widgetAccentable()
                    Text(display.arrow)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(colors.number)
                        .widgetAccentable()
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Text(secondLine)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(colors.detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 6) {
                Image("ComplicationIcon")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .widgetAccentable()
                Text("Trio").font(.headline)
                Spacer(minLength: 0)
            }
        }
    }

    private var secondLine: String {
        if display.isStale { return "no reading for \(display.age)" }
        let age = display.age == "now" ? "now" : "\(display.age) ago"
        let change = display.delta.isEmpty ? display.units : "\(display.delta) \(display.units)"
        return "\(change) · \(age)"
    }
}
