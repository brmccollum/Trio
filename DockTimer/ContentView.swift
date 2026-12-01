import SwiftUI

struct ContentView: View {
    @StateObject private var timer = RaceTimer()
    @State private var showHistory = false

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                header
                splitList
                pad.frame(height: geo.size.height * 0.5)
            }
        }
        .defersSystemGestures(on: .bottom)
        .sheet(isPresented: $showHistory) {
            HistoryView(timer: timer)
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            TimelineView(.animation(paused: timer.phase != .running)) { _ in
                Text(formatTime(timer.elapsed()))
                    .font(.system(size: 68, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
            HStack(spacing: 12) {
                Button {
                    showHistory = true
                } label: {
                    controlLabel("History", color: .gray)
                }
                .disabled(timer.phase == .running)
                .opacity(timer.phase == .running ? 0.3 : 1)

                switch timer.phase {
                case .idle:
                    controlLabel("Reset", color: .gray).opacity(0.3)
                case .running:
                    // Hold, not tap, so a stray touch or a raindrop can't end the race.
                    controlLabel("Hold to STOP", color: .red)
                        .onLongPressGesture(minimumDuration: 0.6) { timer.stop() }
                case .stopped:
                    Button {
                        timer.reset()
                    } label: {
                        controlLabel("Reset", color: .blue)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func controlLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.title3.weight(.bold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var splitList: some View {
        let splits = timer.current?.splits ?? []
        return List {
            ForEach(Array(splits.enumerated()).reversed(), id: \.offset) { index, time in
                SplitRow(place: index + 1, time: time, previous: index > 0 ? splits[index - 1] : nil)
            }
            .onDelete { offsets in
                // Rows are shown newest-first, so map back to positions in the array.
                timer.deleteSplits(at: IndexSet(offsets.map { splits.count - 1 - $0 }))
            }
        }
        .listStyle(.plain)
    }

    private var pad: some View {
        let label: String
        let color: UIColor
        switch timer.phase {
        case .idle: label = "START"; color = .systemGreen
        case .running: label = "TAP"; color = .systemOrange
        case .stopped: label = "STOPPED"; color = .systemGray
        }
        return TapPad(color: color) { timestamp in
            timer.tap(eventUptime: timestamp)
        }
        .overlay(
            Text(label)
                .font(.system(size: 64, weight: .black))
                .foregroundColor(.black.opacity(0.7))
                .allowsHitTesting(false)
        )
    }
}

struct SplitRow: View {
    let place: Int
    let time: Double
    let previous: Double?

    var body: some View {
        HStack {
            Text("\(place)")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .frame(minWidth: 44, alignment: .leading)
            Text(formatTime(time))
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
            Spacer()
            if let previous {
                // Gap to the boat ahead, computed from the displayed hundredths so the numbers add up.
                let gap = centiseconds(time) - centiseconds(previous)
                Text(String(format: "+%d.%02d", gap / 100, gap % 100))
                    .font(.system(size: 22, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }
}
