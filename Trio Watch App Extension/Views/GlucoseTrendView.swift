import SwiftUI

struct GlucoseTrendView: View {
    let state: WatchState
    let rotationDegrees: Double
    let isWatchStateDated: Bool
    /// Off-world only: true while this page is the one showing and nothing covers it (moving decoration).
    var motion: Bool = false
    /// Off-world only: changes when the glitch reveal should play.
    var glitchTick: Int = 0

    /// Determines the status color based on the time elapsed since the last loop
    /// - Parameter timeString: The time string representing minutes since last loop (format: "X min")
    /// - Returns: A color indicating the status:
    ///   - Green: <= 5 minutes
    ///   - Yellow: 5-10 minutes
    ///   - Red: > 10 minutes or invalid time
    private func statusColor(for timeString: String?) -> Color {
        guard let timeString = timeString,
              timeString != "--",
              let minutes = timeString.split(separator: " ").first.flatMap({ Int($0) })
        else {
            return Color.secondary
        }

        guard !isWatchStateDated else {
            return Color.secondary
        }

        switch minutes {
        case ...5:
            return Color.loopGreen
        case 5 ... 10:
            return Color.loopYellow
        case 11...:
            return Color.loopRed
        default:
            return Color.secondary
        }
    }

    var circleSize: CGFloat {
        switch state.deviceType {
        case .watch40mm:
            return 82
        case .watch41mm,
             .watch42mm:
            return 86
        case .watch44mm:
            return 96
        case .unknown,
             .watch45mm:
            return 103
        case .watch49mm:
            return 105
        }
    }

    var lineWidth: CGFloat {
        switch state.deviceType {
        case .watch40mm,
             .watch41mm,
             .watch42mm,
             .watch44mm:
            return 1
        case .unknown,
             .watch45mm:
            return 1.5
        case .watch49mm:
            return 1.5
        }
    }

    var shadowRadius: CGFloat {
        switch state.deviceType {
        case .watch40mm,
             .watch41mm,
             .watch42mm:
            return 8
        case .watch44mm:
            return 9
        case .unknown,
             .watch45mm:
            return 12
        case .watch49mm:
            return 12
        }
    }

    var currentGlucoseFontSize: Font {
        switch state.deviceType {
        case .watch40mm,
             .watch41mm,
             .watch42mm,
             .watch44mm:
            return .title2
        case .unknown,
             .watch45mm:
            return .title
        case .watch49mm:
            return .title
        }
    }

    var minutesAgoFontSize: CGFloat {
        switch state.deviceType {
        case .watch40mm,
             .watch41mm:
            return 9
        case .unknown,
             .watch42mm,
             .watch44mm:
            return 10
        case .watch45mm:
            return 11
        case .watch49mm:
            return 10
        }
    }

    var body: some View {
        VStack {
            ZStack {
                Circle()
                    .stroke(statusColor(for: state.lastLoopTime), lineWidth: lineWidth)
                    .frame(width: circleSize, height: circleSize)
                    .background(Circle().fill(Color.bgDarkBlue))
                    .shadow(color: statusColor(for: state.lastLoopTime), radius: shadowRadius)
                    .overlay {
                        // Off-world: brass hairline just outside the loop-status ring. Takes no space.
                        if state.offworldTheme {
                            Circle()
                                .stroke(WatchOffworldTheme.brass, lineWidth: 1)
                                .padding(-(lineWidth / 2 + 5))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }

                TrendShape(
                    isWatchStateDated: isWatchStateDated,
                    rotationDegrees: rotationDegrees,
                    deviceType: state.deviceType
                )
                .animation(.spring(response: 0.5, dampingFraction: 0.6), value: rotationDegrees)
                .shadow(color: Color.black.opacity(0.5), radius: 5)

                VStack(alignment: .center) {
                    Text(isWatchStateDated ? "--" : state.currentGlucose)
                        .watchOffworldDisplayFont(
                            currentGlucoseFontSize == .title ? .title : .title2,
                            active: state.offworldTheme && !isWatchStateDated
                        )
                        .fontWeight(.semibold)
                        .font(currentGlucoseFontSize)
                        .foregroundStyle(isWatchStateDated ? Color.secondary : state.currentGlucoseColorString.toColor())
                        // Off-world: the half-second glitch reveal, and a halo that breathes slowly.
                        .watchOffworldGlitch(
                            trigger: glitchTick,
                            active: state.offworldTheme && !isWatchStateDated,
                            onScreen: motion
                        )
                        .watchOffworldBreathingGlow(
                            state.currentGlucoseColorString.toColor(),
                            active: state.offworldTheme && !isWatchStateDated,
                            onScreen: motion
                        )

                    if let delta = state.delta {
                        Text(isWatchStateDated ? "--" : delta)
                            .fontWeight(.semibold)
                            .font(.system(.caption))
                            .foregroundStyle(
                                state.offworldTheme && !isWatchStateDated
                                    ? AnyShapeStyle(WatchOffworldTheme.cyan)
                                    : AnyShapeStyle(.secondary)
                            )
                            .watchOffworldDigits(active: state.offworldTheme)
                    }
                }
            }

            Spacer()

            Text(
                isWatchStateDated ?
                    String(localized: "STALE DATA", comment: "Information displayed when watch app data outdated or stale.") :
                    state
                    .lastLoopTime ?? "--"
            )
            .font(.system(size: minutesAgoFontSize))
            .fontWidth(isWatchStateDated ? .expanded : .standard)
            // Off-world: the same line as a slim navy pill with the thin edge, warm-white fixed-width digits.
            .foregroundStyle(state.offworldTheme ? AnyShapeStyle(WatchOffworldTheme.ink) : AnyShapeStyle(.primary))
            .watchOffworldDigits(active: state.offworldTheme)
            .watchOffworldCard(active: state.offworldTheme, cornerRadius: 9, horizontal: 9, vertical: 2)

            Spacer()

        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
