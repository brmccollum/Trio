#if DEBUG && targetEnvironment(simulator)
    import SwiftUI
    import WidgetKit

    struct ComplicationGalleryDebugView: View {
        static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-BaysylShowComplication") }

        private let offworld = ProcessInfo.processInfo.arguments.contains("-BaysylComplicationTheme")
        private let now = Date()

        private func display(minutesOld: Double) -> WatchComplicationDisplay {
            WatchComplicationDisplay(
                snapshot: WatchComplicationSnapshot.make(
                    glucose: "112",
                    trend: "FortyFiveUp",
                    delta: "+4",
                    units: "mg/dL",
                    readingDate: now.addingTimeInterval(-minutesOld * 60),
                    offworld: offworld
                ),
                at: now
            )
        }

        private func colors(_ display: WatchComplicationDisplay) -> ComplicationColors {
            ComplicationColors(display: display, fullColor: true)
        }

        private var slot: Color { Color.white.opacity(0.12) }

        private func circular(_ display: WatchComplicationDisplay) -> some View {
            TrioAccessoryCircularView(display: display, colors: colors(display))
                .frame(width: 50, height: 50)
                .background(Circle().fill(slot))
        }

        private func rectangular(_ display: WatchComplicationDisplay) -> some View {
            TrioAccessoryRectangularView(display: display, colors: colors(display))
                .padding(.horizontal, 8)
                .frame(width: 172, height: 56)
                .background(RoundedRectangle(cornerRadius: 12).fill(slot))
        }

        var body: some View {
            let fresh = display(minutesOld: 3)
            let stale = display(minutesOld: 17)
            ScrollView {
                VStack(spacing: 6) {
                    HStack(spacing: 14) {
                        circular(fresh)
                        circular(stale)
                    }
                    rectangular(fresh)
                    rectangular(stale)
                    Text(fresh.line).font(.system(size: 13, weight: .medium))
                    Text(stale.line).font(.system(size: 13, weight: .medium))
                }
                .frame(maxWidth: .infinity)
            }
            .background(Color.black)
        }
    }
#endif
