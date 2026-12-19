import AVFoundation
import SwiftUI

struct HistoryView: View {
    @ObservedObject var timer: RaceTimer
    @Environment(\.dismiss) private var dismiss
    @State private var videoBytes: Int64 = 0

    private var storage: some View {
        Section {
            NavigationLink {
                VideoStorageView(timer: timer)
            } label: {
                HStack {
                    Label("Video storage", systemImage: "internaldrive")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: videoBytes, countStyle: .file))
                        .foregroundColor(.secondary)
                }
            }
        } footer: {
            Text("See every race video by size, cut them down to the finishes, and copy them to Photos.")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                storage
                Section {
                ForEach(timer.history) { race in
                    NavigationLink {
                        RaceDetailView(timer: timer, raceID: race.id)
                    } label: {
                        HStack(spacing: 12) {
                        if race.video != nil { FinishThumb(race: race) }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(race.label)
                                    .font(.headline)
                                if race.video != nil {
                                    Image(systemName: "video.fill").foregroundColor(.orange)
                                }
                            }
                            Text(race.splits.isEmpty ? "No finishes tapped"
                                 : "\(race.splits.count) finishers · last \(formatTime(race.splits.last ?? 0))")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            if let racers = race.racers, !racers.isEmpty {
                                Label(racers.joined(separator: ", "), systemImage: "mic.fill")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        }
                    }
                }
                .onDelete { offsets in
                    timer.deleteRaces(ids: offsets.map { timer.history[$0].id })
                }
                }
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
                        .font(.title3.weight(.bold))
                        .buttonStyle(.borderedProminent)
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

/// A small picture of a race's finishes from its video: the first finish, then each of the others in turn.
/// Pictures are made once, one at a time, from the nearest quick-to-reach frame (within half a second of the
/// finish) and kept on disk: decoding exact 240 fps frames for every row made the phone run hot.
struct FinishThumb: View {
    let race: Race
    @State private var frames: [UIImage] = []
    @State private var showing = 0

    private static let most = 4

    /// Where in the video each finish is (the first few), or the start of the video if there are none.
    private var moments: [Double] {
        let start = race.videoStart ?? 0
        let finishes = race.splits.prefix(Self.most).map { max(0, $0 - start) }
        return finishes.isEmpty ? [0] : Array(finishes)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if frames.isEmpty {
                Color.gray.opacity(0.25)
                Image(systemName: "video").foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Image(uiImage: frames[min(showing, frames.count - 1)])
                    .resizable()
                    .scaledToFill()
                    .frame(width: 76, height: 76)
                    .clipped()
                if frames.count > 1 {
                    Text("\(min(showing, frames.count - 1) + 1)")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.6))
                        .clipShape(Capsule())
                        .padding(3)
                }
            }
        }
        .frame(width: 76, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: "\(race.video ?? "") \(moments)") {
            guard let file = race.video else { return }
            var found: [UIImage] = []
            for time in moments {
                if Task.isCancelled { return }
                if let image = await ThumbMaker.shared.picture(file: file, at: time) {
                    found.append(image)
                    frames = found
                }
            }
            showing = 0
            // Step through the finishes, about one a second, while this row is on screen.
            while frames.count > 1, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                showing = (showing + 1) % frames.count
            }
        }
    }
}

/// Makes History's small pictures one at a time and keeps them in the caches folder.
actor ThumbMaker {
    static let shared = ThumbMaker()
    private let memory = NSCache<NSString, UIImage>()

    private static var folder: URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func picture(file: String, at time: Double) async -> UIImage? {
        let name = "\(file)-\(Int((time * 10).rounded())).jpg"
        if let image = memory.object(forKey: name as NSString) { return image }
        let saved = Self.folder.appendingPathComponent(name)
        if let image = UIImage(contentsOfFile: saved.path) {
            memory.setObject(image, forKey: name as NSString)
            return image
        }
        let source = Store.videoURL(file)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        // Race videos have a key frame every second; half a second either way always reaches one cheaply.
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let image: UIImage? = await withCheckedContinuation { done in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: time, preferredTimescale: 600))]) { _, picture, _, _, _ in
                done.resume(returning: picture.map { UIImage(cgImage: $0) })
            }
        }
        guard let image else { return nil }
        memory.setObject(image, forKey: name as NSString)
        try? image.jpegData(compressionQuality: 0.7)?.write(to: saved)
        return image
    }
}

/// Every race video by size, with the cut down to the finishes: one at a time or all at once.
struct VideoStorageView: View {
    @ObservedObject var timer: RaceTimer
    @AppStorage("trimVideo") private var trimVideo = true
    @AppStorage("recordSound") private var recordSound = true
    @State private var sizes: [String: Int64] = [:]
    @State private var total: Int64 = 0
    @State private var working: String?
    @State private var confirmAll = false
    @State private var note: String?
    @State private var reviewing: ReviewID?
    @State private var backedUp = Set(UserDefaults.standard.stringArray(forKey: "photosSaved") ?? [])
    @State private var backupNote: String?
    @State private var deleting: Race?

    private func delete(_ race: Race) {
        guard let file = race.video else { return }
        timer.deleteVideo(file: file)
        refresh()
        note = "Video deleted."
    }

    /// Video files not yet copied to Photos, oldest race first.
    private var toBackUp: [(file: String, date: Date)] {
        var seen = Set<String>()
        return timer.history.sorted { $0.startedAt < $1.startedAt }.compactMap { race in
            guard let file = race.video, !backedUp.contains(file), seen.insert(file).inserted,
                  FileManager.default.fileExists(atPath: Store.videoURL(file).path) else { return nil }
            return (file, race.startedAt)
        }
    }

    private func backUp() {
        let list = toBackUp
        backupNote = nil
        working = "Copying to Photos…"
        Task {
            var done = 0
            var failure: String?
            for item in list {
                working = "Copying video \(done + 1) of \(list.count) to Photos…"
                do {
                    try await PhotoSaver.backUp(video: Store.videoURL(item.file), date: item.date)
                    backedUp.insert(item.file)
                    UserDefaults.standard.set(Array(backedUp), forKey: "photosSaved")
                    done += 1
                } catch {
                    failure = error.localizedDescription
                    break
                }
            }
            if let failure {
                backupNote = "Copied \(done) of \(list.count). Stopped: \(failure)"
            } else {
                backupNote = "Copied \(done) video\(done == 1 ? "" : "s") to Photos."
            }
            working = nil
        }
    }

    private struct ReviewID: Identifiable {
        let id: UUID
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Races with a video, biggest first.
    private var races: [Race] {
        timer.history.filter { $0.video != nil }.sorted { (sizes[$0.video!] ?? 0) > (sizes[$1.video!] ?? 0) }
    }

    private func isCut(_ race: Race) -> Bool { race.video?.hasSuffix("-finish.mov") ?? false }

    private func canCut(_ race: Race) -> Bool {
        guard let file = race.video, !isCut(race) else { return false }
        // A recording shared by several races is cut only when every one of them has finishes.
        return timer.history.filter { $0.video == file }.allSatisfy { !$0.splits.isEmpty }
    }

    private func refresh() {
        var found: [String: Int64] = [:]
        for file in Set(timer.history.compactMap(\.video)) {
            found[file] = ((try? FileManager.default.attributesOfItem(atPath: Store.videoURL(file).path)[.size] as? Int64) ?? nil) ?? 0
        }
        sizes = found
        total = Store.videoBytes()
    }

    private func cut(only: Set<String>?) {
        let before = Store.videoBytes()
        note = nil
        working = "Cutting…"
        Task {
            await timer.trimSavedVideos(only: only) { done, count in
                working = count > 1 ? "Cutting video \(done + 1) of \(count)…" : "Cutting…"
            }
            refresh()
            let freed = max(0, before - total)
            note = freed > 0 ? "Freed \(size(freed))." : "Nothing to cut: these videos are already short, or have no finishes."
            working = nil
        }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Race videos on this phone")
                    Spacer()
                    Text(size(total)).foregroundColor(.secondary)
                }
                Toggle("Keep only the finishes from now on", isOn: $trimVideo)
            } footer: {
                Text("On: after STOP, a race video keeps from 2.5 s before the first finish to 2.5 s after the last. A race stopped with no finishes keeps its whole video. Off: the whole race is kept.")
            }
            Section {
                Toggle("Record sound with each race", isOn: $recordSound)
            } footer: {
                Text("The sound of the whole race is kept as its own small file. Videos and clips you save or share stay silent. Play or share the sound from the race in History. Asks for the microphone the first time.")
            }
            Section {
                Button {
                    confirmAll = true
                } label: {
                    Label("Cut all videos down to the finishes", systemImage: "scissors")
                }
                .disabled(working != nil || !races.contains(where: canCut))
                if let working {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(working)
                    }
                }
                if let note { Text(note).font(.footnote).foregroundColor(.secondary) }
            } footer: {
                Text("What is cut away is deleted from this phone for good. If you send videos to your Mac, open Dock Timer on your Wi-Fi first and let them go across: the Mac then keeps the whole race.")
            }
            Section {
                Button {
                    backUp()
                } label: {
                    Label(toBackUp.isEmpty ? "All videos are in Photos" : "Copy \(toBackUp.count) video\(toBackUp.count == 1 ? "" : "s") to Photos",
                          systemImage: "photo.on.rectangle.angled")
                }
                .disabled(working != nil || toBackUp.isEmpty)
                if races.contains(where: canCut) {
                    Text("Some videos are still whole races. Cut them first (above) to back up much smaller files.")
                        .font(.footnote).foregroundColor(.orange)
                }
                if let backupNote { Text(backupNote).font(.footnote).foregroundColor(.secondary) }
            } header: {
                Text("Back up")
            } footer: {
                Text("Puts a copy of each race video in the Photos app, dated when the race was. From there iCloud Photos or the Google Photos app backs them up like any other video, privately to your own account. Each video is copied once; new ones show up here to copy. The copies have no sound.")
            }
            Section {
                ForEach(races) { race in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(race.label).font(.headline)
                            Text(race.splits.isEmpty ? "No finishes yet. Tap to add them from the video."
                                 : "\(race.splits.count) finishes" + (isCut(race) ? " · cut to the finishes" : ""))
                                .font(.footnote)
                                .foregroundColor(race.splits.isEmpty ? .orange : .secondary)
                        }
                        Spacer()
                        Text(size(sizes[race.video ?? ""] ?? 0)).font(.subheadline.monospacedDigit())
                        if canCut(race) {
                            Button("Cut") { cut(only: [race.video ?? ""]) }
                                .buttonStyle(.bordered)
                                .disabled(working != nil)
                        }
                        Button {
                            deleting = race
                        } label: {
                            Image(systemName: "trash").font(.title3).frame(width: 40, height: 40)
                        }
                        .buttonStyle(.borderless)
                        .tint(.red)
                        .disabled(working != nil)
                        .accessibilityLabel("Delete this video")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if working == nil { reviewing = ReviewID(id: race.id) } }
                    .swipeActions {
                        Button("Delete", role: .destructive) { delete(race) }
                    }
                }
            } header: {
                Text("Biggest first")
            } footer: {
                Text("Tap a race to open its video. A video with no finishes can't be cut until you add them there. The bin (or a swipe left) deletes the video for good; the race keeps its times.")
            }
        }
        .navigationTitle("Video storage")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
        .onChange(of: timer.history) { _ in refresh() }
        .confirmationDialog("Cut every race video down to its finishes? The rest of each video is deleted and can't be brought back.",
                            isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Cut all videos", role: .destructive) { cut(only: nil) }
        }
        .confirmationDialog("Delete this video? The race keeps its times. The video can't be brought back.",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { race in
            Button("Delete video", role: .destructive) { delete(race) }
        }
        .fullScreenCover(item: $reviewing) { target in
            VideoReviewView(timer: timer, raceID: target.id)
        }
    }
}

/// Play or share the sound recorded with a race.
struct RaceSoundRow: View {
    let url: URL
    @State private var player: AVAudioPlayer?
    @State private var playing = false

    var body: some View {
        HStack {
            Button {
                if playing {
                    player?.stop()
                    playing = false
                } else {
                    AudioShare.play()
                    if player == nil { player = try? AVAudioPlayer(contentsOf: url) }
                    player?.currentTime = 0
                    playing = player?.play() ?? false
                }
            } label: {
                Label(playing ? "Stop the race sound" : "Play the race sound",
                      systemImage: playing ? "stop.fill" : "speaker.wave.2.fill")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.borderless)
            Spacer()
            ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                .buttonStyle(.borderless)
        }
        .onDisappear { player?.stop() }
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
        race.label
    }

    private func shareText(_ race: Race) -> String {
        let names = race.ledgerNames
        let lines = race.splits.enumerated().map {
            "\($0.offset + 1)  \(formatTime($0.element))" + (names[$0.offset].isEmpty ? "" : "  \(names[$0.offset])")
        }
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
            if let file = race.sound, FileManager.default.fileExists(atPath: Store.soundURL(file).path) {
                RaceSoundRow(url: Store.soundURL(file))
            }
            if let racers = race.racers, !racers.isEmpty {
                Label((race.splits.isEmpty ? "In this race (no finishes were tapped, so there are no times to put them on): "
                       : "In this race: ") + racers.joined(separator: ", "), systemImage: "mic.fill")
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
                SplitRow(place: index + 1, time: time, previous: index > 0 ? race.splits[index - 1] : nil,
                         name: race.ledgerNames[index])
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
    @State private var typed = ""
    @StateObject private var clip = SoundClip()

    /// What was typed, as seconds ("-12.5", "−12,5" and "+3" all count).
    private var typedValue: Double? {
        let text = typed.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), abs(value) < 3600 else { return nil }
        return value
    }

    private func useTyped() {
        guard let value = typedValue else { return }
        delta = (value * 100).rounded() / 100
        typed = ""
    }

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
            // For a START hit by accident well before the real one: whole seconds, or the exact amount.
            HStack(spacing: 8) {
                step("−10", -10)
                step("−1", -1)
                step("+1", 1)
                step("+10", 10)
            }
            HStack(spacing: 8) {
                TextField("Or type seconds, like -12.5", text: $typed)
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .onSubmit { useTyped() }
                    .accessibilityIdentifier("startTyped")
                Button("Set") { useTyped() }
                    .buttonStyle(.bordered)
                    .disabled(typedValue == nil)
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
            // The change only counts once it is applied; a big button so it isn't missed.
            Button {
                timer.adjustStart(raceID: raceID, by: delta)
                dismiss()
            } label: {
                Text(abs(delta) < 0.0005 ? "Move the start to change the times"
                     : String(format: "Apply: every time changes by %+.2f s", delta))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .disabled(abs(delta) < 0.0005)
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
