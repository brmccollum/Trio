import ActivityKit
import SwiftUI
import WidgetKit

/// Optional "Off-world" look for the Live Activity. Appearance only.
///
/// The widget extension shares no storage with the app, so the theme flag arrives in the activity's
/// content state (`ContentState.offworld`). Nil or false means every view draws exactly as stock.
///
/// The colours, the type and the themed views themselves live in `OffworldLiveViews.swift`, which is
/// compiled into the app as well (for its simulator preview). This file is the extension's side: the
/// flag, the rule for the number's colour, and the ActivityKit surface.
enum LiveActivityOffworld {
    static func isOn(_ state: LiveActivityAttributes.ContentState) -> Bool {
        state.offworld == true
    }

    // MARK: - Palette (one set of values, in `OffworldLive`, shared with the app's preview)

    static let background = OffworldLive.background
    static let backgroundLift = OffworldLive.backgroundLift
    static let panel = OffworldLive.panel
    static let gold = OffworldLive.gold
    static let silver = OffworldLive.silver
    static let brass = OffworldLive.brass
    static let ink = OffworldLive.ink
    static let muted = OffworldLive.muted
    static let amber = OffworldLive.amber
    static let violet = OffworldLive.violet
    static let carbGold = OffworldLive.carbGold
    static let chrome = OffworldLive.chrome

    /// In-range glucose colour: cyan, as on the phone's Home screen and the watch.
    static let inRange = OffworldLive.cyan

    static var frameStroke: LinearGradient { OffworldLive.frameStroke }

    // MARK: - Glucose band

    enum Band: Equatable {
        case low
        case inRange
        case high
    }

    /// Same comparisons as the stock static scheme: at or below low is low, at or above high is high.
    static func band(value: Decimal, low: Decimal, high: Decimal) -> Band {
        if value <= low { return .low }
        if value >= high { return .high }
        return .inRange
    }

    /// Band of the current reading against the user's own low and high, or nil when there is no number.
    static func band(_ state: LiveActivityAttributes.ContentState) -> Band? {
        // One rule, shared with the themed views (it also knows that "--" is not a number).
        switch OffworldLive.band(state) {
        case .low: return .low
        case .inRange: return .inRange
        case .high: return .high
        case nil: return nil
        }
    }

    static func isLow(_ state: LiveActivityAttributes.ContentState) -> Bool {
        band(state) == .low
    }

    /// Themed colour for a glucose value. Low is always the stock red. With the dynamic colour scheme
    /// the user's gradient (`stock`) is kept for everything that is not low.
    static func glucoseColor(band: Band?, isStaticScheme: Bool, stock: Color) -> Color {
        switch band {
        case .low:
            return Color.staticLow
        case .inRange:
            return isStaticScheme ? inRange : stock
        case .high:
            return isStaticScheme ? amber : stock
        case nil:
            return ink
        }
    }

    /// Colour of the current reading: themed when the theme is on, otherwise nil (caller keeps stock).
    static func currentGlucoseColor(_ state: LiveActivityAttributes.ContentState, stock: Color) -> Color? {
        guard isOn(state) else { return nil }
        return glucoseColor(band: band(state), isStaticScheme: state.glucoseColorScheme == "staticColor", stock: stock)
    }

    // MARK: - Text styles

    /// Small captions ("IOB", "Updated"): tan when themed, otherwise the given stock style.
    static func labelStyle(
        _ state: LiveActivityAttributes.ContentState,
        stock: some ShapeStyle = HierarchicalShapeStyle.primary
    ) -> AnyShapeStyle {
        isOn(state) ? AnyShapeStyle(muted) : AnyShapeStyle(stock)
    }

    /// Values: the given accent when themed, otherwise stock primary. Stale always falls back to secondary.
    static func valueStyle(_ state: LiveActivityAttributes.ContentState, themed: Color, isStale: Bool) -> AnyShapeStyle {
        if isStale { return AnyShapeStyle(.secondary) }
        return isOn(state) ? AnyShapeStyle(themed) : AnyShapeStyle(.primary)
    }

    // MARK: - Font

    /// The big-number face: Orbitron Black, or SF Expanded Black when the font could not be loaded.
    static func display(size: CGFloat) -> Font {
        OffworldLive.display(size: size)
    }
}

extension View {
    /// Big-number face and a soft glow in the reading's colour, only when the theme is on.
    @ViewBuilder func liveActivityOffworldNumber(
        _ state: LiveActivityAttributes.ContentState,
        size: CGFloat,
        color: Color
    ) -> some View {
        if LiveActivityOffworld.isOn(state) {
            font(LiveActivityOffworld.display(size: size))
                .shadow(color: color.opacity(0.55), radius: 5)
        } else {
            self
        }
    }
}

/// Red "LOW" tag beside the number while the theme is on and the reading is at or below the user's low.
struct LiveActivityOffworldLowTag: View {
    let state: LiveActivityAttributes.ContentState

    var body: some View {
        if LiveActivityOffworld.isOn(state), LiveActivityOffworld.isLow(state) {
            Text(verbatim: "LOW")
                .font(.system(size: 12, weight: .heavy).width(.expanded))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.staticLow))
                .accessibilityLabel(Text(verbatim: "Low glucose"))
        }
    }
}

/// Lock-screen surface for the themed Live Activity: the shared near-black fill and brass frame
/// (red while the reading is low), plus the ActivityKit tints.
struct LiveActivityOffworldSurface: ViewModifier {
    let state: LiveActivityAttributes.ContentState
    let isWatchOS: Bool

    func body(content: Content) -> some View {
        content
            .modifier(OffworldLiveSurface(state: state, shape: ContainerRelativeShape(), padding: isWatchOS ? 10 : 12))
            .privacySensitive()
            .activityBackgroundTint(LiveActivityOffworld.background)
            .activitySystemActionForegroundColor(LiveActivityOffworld.ink)
    }
}
