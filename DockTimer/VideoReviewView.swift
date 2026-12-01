import AVFoundation
import SwiftUI

/// Steps through a race video one real frame at a time, using each frame's own capture time.
@MainActor
final class FrameScrubber: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var frames: [CMTime] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = true
    private(set) var isLoaded = false

    private var videoStart = 0.0
    private var seeking = false
    private var queuedSeek: CMTime?
    private var timeObserver: Any?

    /// Race time of the frame on screen.
    var raceTime: Double { raceTime(ofFrame: index) }

    var frameRate: Double {
        guard frames.count > 1 else { return 0 }
        return Double(frames.count - 1) / (frames[frames.count - 1].seconds - frames[0].seconds)
    }

    func raceTime(ofFrame i: Int) -> Double {
        guard frames.indices.contains(i) else { return videoStart }
        return frames[i].seconds - frames[0].seconds + videoStart
    }

    func load(url: URL, videoStart: Double, showing raceTime: Double?) {
        guard !isLoaded else { return }
        isLoaded = true
        self.videoStart = videoStart
        player.actionAtItemEnd = .pause
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        Task {
            frames = await Self.frameTimes(of: AVURLAsset(url: url))
            isLoading = false
            if let raceTime { show(raceTime: raceTime) } else { show(frame: 0) }
        }
    }

    /// Every frame's presentation time, read from the file without decoding any pictures.
    nonisolated static func frameTimes(of asset: AVURLAsset) async -> [CMTime] {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) > 0 {
                times.append(CMSampleBufferGetPresentationTimeStamp(sample))
            }
        }
        // Samples come out in decode order; they are shown in presentation order.
        return times.sorted { CMTimeCompare($0, $1) < 0 }
    }

    func show(raceTime t: Double) {
        show(frame: nearestFrame(toFileSeconds: t - videoStart + (frames.first?.seconds ?? 0)))
    }

    func step(_ count: Int) { show(frame: index + count) }

    func show(frame i: Int) {
        guard !frames.isEmpty else { return }
        stopPlayback()
        index = min(max(0, i), frames.count - 1)
        seek(frames[index])
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func pause() {
        guard isPlaying else { return }
        stopPlayback()
        index = frame(atOrBefore: player.currentTime().seconds)
        seek(frames[index])
    }

    private func play() {
        guard !frames.isEmpty else { return }
        if index >= frames.count - 1 { show(frame: 0) }
        isPlaying = true
        // Quarter speed: 240 fps footage plays back at 60 fps.
        player.rate = 0.25
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            Task { @MainActor in self?.follow(time) }
        }
    }

    private func follow(_ time: CMTime) {
        guard isPlaying else { return }
        index = frame(atOrBefore: time.seconds)
        if player.rate == 0 { pause() }
    }

    private func stopPlayback() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if isPlaying {
            isPlaying = false
            player.pause()
        }
    }

    /// Exact-frame seeks, never more than one in flight, so dragging stays smooth.
    private func seek(_ time: CMTime) {
        if seeking {
            queuedSeek = time
            return
        }
        seeking = true
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if let next = self.queuedSeek {
                    self.queuedSeek = nil
                    self.seek(next)
                }
            }
        }
    }

    private func firstFrame(atOrAfter seconds: Double) -> Int {
        var lo = 0, hi = frames.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].seconds < seconds { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func frame(atOrBefore seconds: Double) -> Int {
        guard !frames.isEmpty else { return 0 }
        let i = firstFrame(atOrAfter: seconds)
        if i < frames.count, frames[i].seconds - seconds < 0.0001 { return i }
        return max(0, i - 1)
    }

    private func nearestFrame(toFileSeconds seconds: Double) -> Int {
        guard !frames.isEmpty else { return 0 }
        let i = firstFrame(atOrAfter: seconds)
        if i == frames.count { return frames.count - 1 }
        if i > 0, seconds - frames[i - 1].seconds < frames[i].seconds - seconds { return i - 1 }
        return i
    }
}

/// Frame-by-frame finish review for a video-mode race.
struct VideoReviewView: View {
    @ObservedObject var timer: RaceTimer
    let raceID: UUID
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scrubber = FrameScrubber()
    @State private var selected: Int?
    @State private var dragStartFrame: Int?

    private var race: Race? { timer.race(id: raceID) }

    var body: some View {
        NavigationStack {
            Group {
                if let race, let file = race.video {
                    review(race)
                        .onAppear {
                            selected = race.splits.isEmpty ? nil : 0
                            scrubber.load(url: Store.videoURL(file), videoStart: race.videoStart ?? 0,
                                          showing: race.splits.first)
                        }
                } else {
                    Text("This race has no video.").foregroundColor(.secondary)
                }
            }
            .navigationTitle("Finish video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if let file = race?.video {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: Store.videoURL(file))
                    }
                }
            }
        }
        .onDisappear { scrubber.pause() }
    }

    private func review(_ race: Race) -> some View {
        VStack(spacing: 0) {
            PlayerView(player: scrubber.player)
                .overlay {
                    if scrubber.isLoading {
                        ProgressView("Reading frames…")
                            .tint(.white)
                            .foregroundColor(.white)
                    }
                }
                // Drag sideways anywhere on the picture to jog: about one frame per 6 points.
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { drag in
                            let start = dragStartFrame ?? scrubber.index
                            dragStartFrame = start
                            scrubber.show(frame: start + Int(drag.translation.width / 6))
                        }
                        .onEnded { _ in dragStartFrame = nil }
                )
                .frame(maxHeight: .infinity)

            frameReadout
            stepButtons
            actionButtons(race)
            splitList(race)
                .frame(height: 210)
        }
    }

    // Below the picture, so it never hides a bow.
    private var frameReadout: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(formatPrecise(scrubber.raceTime))
                .font(.system(size: 34, weight: .bold, design: .monospaced))
            Spacer()
            if !scrubber.frames.isEmpty {
                Text("frame \(scrubber.index + 1)/\(scrubber.frames.count) · \(Int(scrubber.frameRate.rounded())) fps")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var stepButtons: some View {
        HStack(spacing: 8) {
            stepButton("−10") { scrubber.step(-10) }
            stepButton("−1") { scrubber.step(-1) }
            Button {
                scrubber.togglePlay()
            } label: {
                Image(systemName: scrubber.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            stepButton("+1") { scrubber.step(1) }
            stepButton("+10") { scrubber.step(10) }
        }
        .disabled(scrubber.frames.isEmpty)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private func stepButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title3.weight(.bold).monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color.gray.opacity(0.25))
                .foregroundColor(.primary)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private func actionButtons(_ race: Race) -> some View {
        HStack(spacing: 8) {
            if let selected, race.splits.indices.contains(selected) {
                Button {
                    self.selected = timer.setSplit(raceID: raceID, index: selected, to: scrubber.raceTime)
                } label: {
                    actionLabel("Move #\(selected + 1) to this frame", color: .orange)
                }
            }
            Button {
                selected = timer.addSplit(raceID: raceID, time: scrubber.raceTime)
            } label: {
                actionLabel("Add finish here", color: .green)
            }
        }
        .disabled(scrubber.frames.isEmpty)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func actionLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func splitList(_ race: Race) -> some View {
        List {
            ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                Button {
                    selected = index
                    scrubber.show(raceTime: time)
                } label: {
                    SplitRow(place: index + 1, time: time, previous: index > 0 ? race.splits[index - 1] : nil)
                        .foregroundColor(.primary)
                }
                .listRowBackground(selected == index ? Color.orange.opacity(0.25) : Color.clear)
            }
            .onDelete { offsets in
                for index in offsets.sorted(by: >) {
                    timer.deleteSplit(raceID: raceID, index: index)
                }
                selected = nil
            }
        }
        .listStyle(.plain)
        .overlay {
            if race.splits.isEmpty {
                Text("No finishes yet. Find the bow on the line and tap Add finish here.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
    }
}

/// Shows whatever frame the player is parked on.
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PlayerUIView, context: Context) {}
}
