import SwiftUI

struct HistoryView: View {
    @ObservedObject var timer: RaceTimer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(timer.history) { race in
                    NavigationLink {
                        RaceDetailView(timer: timer, raceID: race.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(race.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.headline)
                                if race.video != nil {
                                    Image(systemName: "video.fill").foregroundColor(.orange)
                                }
                            }
                            Text("\(race.splits.count) finishers · last \(formatTime(race.splits.last ?? 0))")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    timer.deleteRaces(ids: offsets.map { timer.history[$0].id })
                }
            }
            .overlay {
                if timer.history.isEmpty {
                    Text("No saved races yet").foregroundColor(.secondary)
                }
            }
            .navigationTitle("History")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct RaceDetailView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @State private var reviewing = false
    @State private var adjusting = false
    @State private var hearing = false

    var body: some View {
        if let race = timer.race(id: raceID) {
            detail(race)
        } else {
            Text("This race was deleted.").foregroundColor(.secondary)
        }
    }

    private func title(_ race: Race) -> String {
        race.startedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private func shareText(_ race: Race) -> String {
        let lines = race.splits.enumerated().map { "\($0.offset + 1)  \(formatTime($0.element))" }
        return ([title(race)] + lines).joined(separator: "\n")
    }

    private func detail(_ race: Race) -> some View {
        List {
            if race.heardGo == true {
                VStack(alignment: .leading, spacing: 8) {
                    Label(race.goEstimated == true
                          ? "Started on the radio GO (estimated: check with Hear it)"
                          : race.goCorrection.map { String(format: "Started on the radio GO. Your tap was %.2f s later and was moved back.", $0) }
                          ?? "Started on the radio GO.", systemImage: "ear")
                        .foregroundColor(race.goEstimated == true ? .orange : .green)
                    HStack(spacing: 16) {
                        if race.goSound != nil {
                            Button("Hear it") { hearing = true }
                        }
                        if race.goCorrection != nil {
                            Button("Undo, keep my tap") { timer.undoHeardGo(raceID: raceID) }
                        }
                    }
                    .buttonStyle(.borderless)
                }
                .font(.footnote.weight(.semibold))
            }
            Button {
                adjusting = true
            } label: {
                Label("Adjust start…", systemImage: "clock.arrow.circlepath")
                    .font(.footnote.weight(.semibold))
            }
            if race.linkedStart == true || (race.startAdjust ?? 0) != 0 {
                HStack(spacing: 10) {
                    if race.linkedStart == true {
                        Label("Started from the start line", systemImage: "link").foregroundColor(.green)
                    }
                    if let adjust = race.startAdjust, adjust != 0 {
                        Text(String(format: "Start adjusted %+.2f s", adjust)).foregroundColor(.orange)
                    }
                }
                .font(.footnote.weight(.semibold))
            }
            ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                SplitRow(place: index + 1, time: time, previous: index > 0 ? race.splits[index - 1] : nil)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title(race))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if race.video != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        reviewing = true
                    } label: {
                        Label("Video", systemImage: "video")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    adjusting = true
                } label: {
                    Label("Adjust start", systemImage: "clock.arrow.circlepath")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: shareText(race))
            }
        }
        .sheet(isPresented: $adjusting) {
            AdjustStartView(timer: timer, raceID: raceID)
        }
        .sheet(isPresented: $hearing) {
            GoSoundView(timer: timer, raceID: raceID)
        }
        .fullScreenCover(isPresented: $reviewing) {
            VideoReviewView(timer: timer, raceID: raceID)
        }
    }
}

/// Shifts every time in a race at once, for a START tapped late (say on a radio "go") or early.
struct AdjustStartView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var delta = 0.0

    var body: some View {
        NavigationStack {
            Group {
                if let race = timer.race(id: raceID) {
                    content(race)
                } else {
                    Text("This race was deleted.").foregroundColor(.secondary)
                }
            }
            .navigationTitle("Adjust start")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        timer.adjustStart(raceID: raceID, by: delta)
                        dismiss()
                    }
                    .disabled(delta == 0)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func content(_ race: Race) -> some View {
        VStack(spacing: 18) {
            Text("START tapped late? Add the delay and every time gets that much longer. Tapped early? Take it off.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Text(String(format: "%+.2f s", delta))
                .font(.system(size: 52, weight: .bold, design: .monospaced))
            HStack(spacing: 8) {
                step("−0.1", -0.1)
                step("−0.01", -0.01)
                step("+0.01", 0.01)
                step("+0.1", 0.1)
            }
            if let first = race.splits.first {
                Text("First finish \(formatTime(first)) → \(formatTime(first + delta))")
                    .font(.headline.monospacedDigit())
            }
            if let total = race.startAdjust, total != 0 {
                Text(String(format: "Already adjusted %+.2f s", total))
                    .font(.footnote)
                    .foregroundColor(.orange)
            }
        }
        .padding()
    }

    private func step(_ title: String, _ amount: Double) -> some View {
        Button {
            delta = ((delta + amount) * 100).rounded() / 100
        } label: {
            Text(title)
                .font(.title3.weight(.bold).monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Color.gray.opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}
