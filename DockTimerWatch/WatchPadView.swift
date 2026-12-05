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

    /// STOP, then every finish in order. After STOP it stays here so the times can be read;
    /// swipe back to the pad to start the next race.
    private var stopPage: some View {
        ScrollView {
            VStack(spacing: 6) {
                clock.font(.system(size: 24, weight: .semibold, design: .monospaced))
                if race.phase == .running {
                    Button(role: .destructive) {
                        race.stop()
                    } label: {
                        Text("STOP").font(.title3.weight(.black)).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .tint(.red)
                } else {
                    Text(race.phase == .stopped ? "Stopped. Swipe back and tap START for the next race."
                         : "Swipe back and tap START.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                }
                ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                    HStack(spacing: 6) {
                        Text("\(index + 1)").font(.system(size: 15, weight: .bold)).frame(width: 20, alignment: .leading)
                        Text(Self.format(time)).font(.system(size: 17, weight: .semibold, design: .monospaced))
                        if index < race.names.count, !race.names[index].isEmpty {
                            Text(race.names[index]).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if race.splits.isEmpty, race.phase != .idle {
                    Text("No finishes yet.").font(.footnote).foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 6)
        }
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
