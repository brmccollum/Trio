import SwiftUI

struct HistoryView: View {
    @ObservedObject var timer: RaceTimer
    @Environment(\.dismiss) private var dismiss
    @AppStorage("trimVideo") private var trimVideo = true
    @State private var videoBytes: Int64 = 0
    @State private var trimming = false
    @State private var confirmTrim = false
    @State private var trimNote: String?

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var storage: some View {
        Section {
            Toggle("Keep only the finishes", isOn: $trimVideo)
            HStack {
                Text("Race videos on this phone")
                Spacer()
                Text(size(videoBytes)).foregroundColor(.secondary)
            }
            Button {
                confirmTrim = true
            } label: {
                if trimming {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Cutting videos…")
                    }
                } else {
                    Label("Cut saved videos down to the finishes", systemImage: "scissors")
                }
            }
            .disabled(trimming || videoBytes == 0)
            .confirmationDialog("Cut every saved race video down to its finishes? The rest of each video is deleted and can't be brought back.",
                                isPresented: $confirmTrim, titleVisibility: .visible) {
                Button("Cut saved videos", role: .destructive) {
                    trimming = true
                    trimNote = nil
                    Task {
                        let before = Store.videoBytes()
                        await timer.trimSavedVideos()
                        videoBytes = Store.videoBytes()
                        trimNote = "Freed \(size(max(0, before - videoBytes)))."
                        trimming = false
                    }
                }
            }
            if let trimNote { Text(trimNote).font(.footnote).foregroundColor(.secondary) }
        } header: {
            Text("Video storage")
        } footer: {
            Text("On: after STOP, a race video keeps from 2.5 s before the first finish to 2.5 s after the last, and the rest is deleted. A race stopped with no finishes keeps its whole video. Off: the whole race is kept (about a gigabyte per four minutes).")
        }
    }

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
                storage
                MacLinkSection(races: timer.history)
                Section {
                    NavigationLink {
                        LabsView(timer: timer)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Labs (beta)").font(.headline)
                                Text("Photo finish, name the finishers, timing stats")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "flask").foregroundColor(.purple)
                        }
                    }
                }
            }
            .overlay {
                if timer.history.isEmpty {
                    Text("No saved races yet").foregroundColor(.secondary)
                }
            }
            .navigationTitle("History")
            .onAppear { videoBytes = Store.videoBytes() }
            .onChange(of: timer.history) { _ in videoBytes = Store.videoBytes() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    NavigationLink {
                        LabsView(timer: timer)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "flask")
                            Text("Labs")
                        }
                    }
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
            if let message = race.startDescription {
                Label(message, systemImage: "ear")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(race.goEstimated == true ? .orange : .green)
            }
            Button {
                adjusting = true
            } label: {
                Label(race.goSound != nil ? "Hear & adjust start…" : "Adjust start…", systemImage: "clock.arrow.circlepath")
                    .font(.footnote.weight(.semibold))
            }
            if let course = race.course {
                Label(String(format: "Course ≈ %.0f m (give or take %.0f m), start phone to finish phone by GPS",
                             course.metres, course.error), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.blue)
            }
            if race.linkedStart == true || (race.goSound == nil && (race.startAdjust ?? 0) != 0) {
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

        .fullScreenCover(isPresented: $reviewing) {
            VideoReviewView(timer: timer, raceID: raceID)
        }
    }
}

/// Shifts every time in a race at once, for a START tapped late or early. When the radio "go" was
/// saved, shows it as a waveform with the start marked, so the start can be placed on the word by eye
/// and by ear.
struct AdjustStartView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var delta = 0.0
    @StateObject private var clip = SoundClip()

    var body: some View {
        NavigationStack {
            ScrollView {
                if let race = timer.race(id: raceID) {
                    content(race)
                } else {
                    Text("This race was deleted.").foregroundColor(.secondary)
                }
            }
            .navigationTitle("Start")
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
                    .disabled(abs(delta) < 0.0005)
                }
            }
        }
        .onDisappear { clip.stop() }
    }

    private func content(_ race: Race) -> some View {
        VStack(spacing: 18) {
            if let file = race.goSound, let clipStart = race.soundStartRaceTime {
                soundSection(race, file: file, clipStart: clipStart)
            }
            Text(race.goSound == nil
                 ? "START tapped late? Add the delay and every time gets that much longer. Tapped early? Take it off."
                 : "Move the start by hundredths, or drag on the sound. Every time in this race moves with it.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Text(String(format: "%+.2f s", delta))
                .font(.system(size: 46, weight: .bold, design: .monospaced))
            HStack(spacing: 8) {
                step("−0.1", -0.1)
                step("−0.01", -0.01)
                step("+0.01", 0.01)
                step("+0.1", 0.1)
            }
            Text("+ means the real start was earlier, so times get longer")
                .font(.caption)
                .foregroundColor(.secondary)
            if let first = race.splits.first {
                Text("First finish \(formatTime(first)) → \(formatTime(first + delta))")
                    .font(.headline.monospacedDigit())
            }
            if race.goSound == nil, let total = race.startAdjust, total != 0 {
                Text(String(format: "Already adjusted by hand %+.2f s", total))
                    .font(.footnote)
                    .foregroundColor(.orange)
            }
        }
        .padding()
    }

    // MARK: Sound

    private func soundSection(_ race: Race, file: String, clipStart: Double) -> some View {
        // Clip time x is race time clipStart + x, so the start (race time 0, moved earlier by delta)
        // sits at x = -clipStart - delta.
        let startMark = -clipStart - delta
        var marks: [SoundWaveform.Mark] = []
        if let go = race.goSoundOffset {
            marks.append(.init(time: go, color: .green, label: "go"))
        }
        if let tap = race.tapInSound {
            marks.append(.init(time: tap, color: .orange, label: "tap"))
        }
        // The start last, so it draws on top.
        marks.append(.init(time: startMark, color: Neon.line, label: "start"))
        return VStack(alignment: .leading, spacing: 10) {
            Text("Radio around the start")
                .font(.headline)
            TimelineView(.animation(paused: !clip.isPlaying)) { _ in
                SoundWaveform(peaks: clip.peaks, duration: clip.duration, marks: marks,
                              playhead: clip.isPlaying ? clip.currentTime : nil) { x in
                    delta = ((-clipStart - x) * 100).rounded() / 100
                }
            }
            .frame(height: 130)
            .padding(.bottom, 14)
            Text("Pink is where the clock starts. Green is where the radio GO began; orange is where you tapped. Drag on the sound to move the start anywhere.")
                .font(.caption)
                .foregroundColor(.secondary)
            HStack(spacing: 10) {
                if let go = race.goSoundOffset {
                    Button {
                        delta = -clipStart - go
                    } label: {
                        Text("Start on the radio GO")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .tint(.green)
                }
                if let tap = race.tapInSound {
                    Button {
                        delta = -clipStart - tap
                    } label: {
                        Text("Start on my tap")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                }
            }
            HStack(spacing: 10) {
                Button {
                    clip.play(from: 0)
                } label: {
                    Label("Play", systemImage: "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    clip.play(from: max(0, startMark - 0.4))
                } label: {
                    Label("Play at start", systemImage: "play.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
        }
        .onAppear { clip.load(Store.soundURL(file)) }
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
