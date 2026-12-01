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
                ShareLink(item: shareText(race))
            }
        }
        .fullScreenCover(isPresented: $reviewing) {
            VideoReviewView(timer: timer, raceID: raceID)
        }
    }
}
