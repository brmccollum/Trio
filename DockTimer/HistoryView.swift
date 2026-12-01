import SwiftUI

struct HistoryView: View {
    @ObservedObject var timer: RaceTimer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(timer.history) { race in
                    NavigationLink {
                        RaceDetailView(race: race)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(race.startedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.headline)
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
    let race: Race

    private var title: String {
        race.startedAt.formatted(date: .abbreviated, time: .shortened)
    }

    private var shareText: String {
        let lines = race.splits.enumerated().map { "\($0.offset + 1)  \(formatTime($0.element))" }
        return ([title] + lines).joined(separator: "\n")
    }

    var body: some View {
        List {
            ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                SplitRow(place: index + 1, time: time, previous: index > 0 ? race.splits[index - 1] : nil)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: shareText)
            }
        }
    }
}
