import SwiftUI

/// One big pad that fires on finger-down, and a second page (swipe left) with STOP.
struct WatchPadView: View {
    @ObservedObject var race: WatchRace
    @State private var page = 0
    @State private var down = false

    var body: some View {
        TabView(selection: $page) {
            pad.tag(0)
            stopPage.tag(1)
        }
        .tabViewStyle(.page)
    }

    private var pad: some View {
        let running = race.phase == .running
        return ZStack {
            (running ? Color.orange : Color.green)
                .opacity(down ? 0.55 : 1)
                .ignoresSafeArea()
            VStack(spacing: 2) {
                clock.font(.system(size: 30, weight: .semibold, design: .monospaced))
                Text(running ? "TAP" : "START")
                    .font(.system(size: 40, weight: .black))
                if running || race.phase == .stopped {
                    Text(race.lastSplit.map { "\(race.finishes) · \(Self.format($0))" } ?? "\(race.finishes) finished")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                }
                if !race.phoneReachable {
                    Text("phone not connected: taps are kept and sent later")
                        .font(.system(size: 10, weight: .semibold))
                        .multilineTextAlignment(.center)
                }
            }
            .foregroundColor(.black.opacity(0.8))
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 4)
        }
        // Fires when the finger lands, not when it lifts.
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !down else { return }
                    down = true
                    race.tap()
                }
                .onEnded { _ in down = false }
        )
    }

    private var stopPage: some View {
        VStack(spacing: 8) {
            clock.font(.system(size: 26, weight: .semibold, design: .monospaced))
            if race.phase == .running {
                Button(role: .destructive) {
                    race.stop()
                    page = 0
                } label: {
                    Text("STOP").font(.title2.weight(.black)).frame(maxWidth: .infinity, minHeight: 60)
                }
                .tint(.red)
            } else {
                Text(race.phase == .stopped ? "Stopped. Tap the pad to start the next race." : "Swipe back and tap START.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 6)
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 0.05)) { context in
            Text(Self.format(race.elapsed(at: context.date)))
        }
    }

    static func format(_ t: Double) -> String {
        let cs = Int((max(0, t) * 100).rounded(.down))
        return String(format: "%d:%02d.%02d", cs / 6000, (cs / 100) % 60, cs % 100)
    }
}
