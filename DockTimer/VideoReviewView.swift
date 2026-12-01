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
    /// Picture shape as displayed (upright), for placing the finish line.
    @Published private(set) var videoSize = CGSize(width: 1080, height: 1920)
    private(set) var isLoaded = false

    private var videoStart = 0.0
    private var seeking = false
    private var queuedSeek: CMTime?
    private var timeObserver: Any?

    /// Race time of the frame on screen.
    var raceTime: Double { raceTime(ofFrame: index) }

    /// The frame on screen as a time in the movie file, and the race time of the movie's zero.
    var assetTime: Double { frames.indices.contains(index) ? frames[index].seconds : 0 }
    var raceTimeAtAssetZero: Double { videoStart - (frames.first?.seconds ?? 0) }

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
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let upright = CGRect(origin: .zero, size: size).applying(transform)
                videoSize = CGSize(width: abs(upright.width), height: abs(upright.height))
            }
            frames = await Self.frameTimes(of: asset)
            // A seek sent before the player is ready is dropped, which left the first frame on screen.
            for _ in 0..<100 where player.currentItem?.status != .readyToPlay {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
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
    @AppStorage("finishLine") private var defaultLine = FinishLine()
    @State private var selected: Int?
    @State private var dragStartFrame: Int?
    @State private var zoom: CGFloat = 1
    @State private var zoomAtPinchStart: CGFloat = 1
    @State private var clip: ClipState = .idle

    private enum ClipState: Equatable {
        case idle, saving, saved
        case failed(String)
    }

    private var race: Race? { timer.race(id: raceID) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let race, let file = race.video {
                VStack(spacing: 0) {
                    videoArea(race, file: file)
                    controls(race)
                }
                .onAppear {
                    selected = race.splits.isEmpty ? nil : 0
                    scrubber.load(url: Store.videoURL(file), videoStart: race.videoStart ?? 0,
                                  showing: race.splits.first)
                }
            } else {
                VStack(spacing: 16) {
                    Text("This race has no video.").foregroundColor(.secondary)
                    Button("Done") { dismiss() }
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .onDisappear { scrubber.pause() }
    }

    // MARK: Picture

    private func lineBinding(_ race: Race) -> Binding<FinishLine> {
        Binding(
            get: { race.line ?? defaultLine },
            set: { timer.setLine(raceID: raceID, line: $0) }
        )
    }

    private func videoArea(_ race: Race, file: String) -> some View {
        GeometryReader { geo in
            let rect = AVMakeRect(aspectRatio: scrubber.videoSize, insideRect: CGRect(origin: .zero, size: geo.size))
            let mid = (race.line ?? defaultLine).midpoint
            // Zoom in on the finish line itself.
            let anchor = UnitPoint(x: (rect.minX + rect.width * mid.x) / max(geo.size.width, 1),
                                   y: (rect.minY + rect.height * mid.y) / max(geo.size.height, 1))
            ZStack {
                PlayerView(player: scrubber.player)
                // The ends can be dragged only unzoomed, so a jog never moves the line by accident.
                FinishLineOverlay(line: lineBinding(race), videoSize: scrubber.videoSize, editable: zoom == 1)
            }
            .scaleEffect(zoom, anchor: anchor)
        }
        .clipped()
        .contentShape(Rectangle())
        // Drag sideways to jog, about one frame per 6 points.
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { drag in
                    let start = dragStartFrame ?? scrubber.index
                    dragStartFrame = start
                    scrubber.show(frame: start + Int(drag.translation.width / 6))
                }
                .onEnded { _ in dragStartFrame = nil }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { zoom = min(max(1, zoomAtPinchStart * $0), 8) }
                .onEnded { _ in zoomAtPinchStart = zoom }
        )
        .onTapGesture(count: 2) {
            withAnimation(.easeOut(duration: 0.2)) { zoom = zoom > 1 ? 1 : 3 }
            zoomAtPinchStart = zoom
        }
        .overlay {
            if scrubber.isLoading {
                ProgressView("Reading frames…").tint(.white).foregroundColor(.white)
            }
        }
        .overlay(alignment: .top) { topBar(file: file) }
        .overlay(alignment: .bottom) { clipToast }
    }

    @ViewBuilder
    private var clipToast: some View {
        switch clip {
        case .idle:
            EmptyView()
        case .saving:
            toast("Making a slow-motion clip of these 4 seconds…")
        case .saved:
            toast("Saved to Photos ✓")
        case .failed(let reason):
            toast(reason)
        }
    }

    private func toast(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .liquidBackground(tint: .black, cornerRadius: 16)
            .padding(12)
            .allowsHitTesting(false)
    }

    /// Saves the 2 seconds either side of the frame on screen to Photos, at quarter speed,
    /// with the race clock and the finish line drawn in.
    private func saveClip(file: String) {
        guard let race, !scrubber.frames.isEmpty else { return }
        scrubber.pause()
        let line = race.line ?? defaultLine
        let center = scrubber.assetTime
        let zero = scrubber.raceTimeAtAssetZero
        clip = .saving
        Task {
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent("Finish \(formatTime(zero + center).replacingOccurrences(of: ":", with: "-")).mov")
            do {
                try await ClipExporter.export(source: Store.videoURL(file), center: center, raceTimeAtZero: zero,
                                              line: (CGPoint(x: line.x1, y: line.y1), CGPoint(x: line.x2, y: line.y2)),
                                              to: output)
                try await PhotoSaver.save(video: output)
                clip = .saved
            } catch {
                clip = .failed(error.localizedDescription)
            }
            try? FileManager.default.removeItem(at: output)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if clip != .saving { clip = .idle }
        }
    }

    private func topBar(file: String) -> some View {
        HStack {
            Button("Done") { dismiss() }
                .font(.headline)
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .liquidBackground(tint: .black, cornerRadius: 20)
            Spacer()
            if zoom > 1 {
                Text("\(String(format: "%.1f", zoom))×")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .liquidBackground(tint: .black, cornerRadius: 14)
            }
            Spacer()
            Button {
                saveClip(file: file)
            } label: {
                Label(clip == .saving ? "Saving…" : "Save ±2 s", systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .liquidBackground(tint: Neon.line, cornerRadius: 20)
            }
            .disabled(clip == .saving || scrubber.frames.isEmpty)
            ShareLink(item: Store.videoURL(file)) {
                Image(systemName: "square.and.arrow.up")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .liquidBackground(tint: .black, cornerRadius: 20)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    // MARK: Controls

    private func controls(_ race: Race) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(formatPrecise(scrubber.raceTime))
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                Spacer()
                if !scrubber.frames.isEmpty {
                    Text("frame \(scrubber.index + 1)/\(scrubber.frames.count) · \(Int(scrubber.frameRate.rounded())) fps")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.gray)
                }
            }
            HStack(spacing: 8) {
                stepButton("−10") { scrubber.step(-10) }
                stepButton("−1") { scrubber.step(-1) }
                Button {
                    scrubber.togglePlay()
                } label: {
                    Image(systemName: scrubber.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .liquidBackground(tint: .blue, cornerRadius: 12)
                }
                stepButton("+1") { scrubber.step(1) }
                stepButton("+10") { scrubber.step(10) }
            }
            HStack(spacing: 8) {
                if let selected, race.splits.indices.contains(selected) {
                    Button {
                        self.selected = timer.setSplit(raceID: raceID, index: selected, to: scrubber.raceTime)
                    } label: {
                        actionLabel("Move #\(selected + 1) here", tint: .orange)
                    }
                }
                Button {
                    selected = timer.addSplit(raceID: raceID, time: scrubber.raceTime)
                } label: {
                    actionLabel("Add finish here", tint: .green)
                }
            }
            finishChips(race)
        }
        .disabled(scrubber.frames.isEmpty)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func stepButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .liquidBackground(tint: .white, cornerRadius: 12)
        }
    }

    private func actionLabel(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(tint.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Finishes as a row of chips: tap one to jump to its frame, press and hold to delete it.
    private func finishChips(_ race: Race) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if race.splits.isEmpty {
                    Text("No finishes yet. Put the bow on the line and tap Add finish here.")
                        .font(.footnote)
                        .foregroundColor(.gray)
                        .frame(height: 40)
                }
                ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                    Button {
                        selected = index
                        scrubber.show(raceTime: time)
                    } label: {
                        Text("\(index + 1)  \(formatTime(time))")
                            .font(.system(size: 17, weight: .bold, design: .monospaced))
                            .foregroundColor(selected == index ? .black : .white)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(selected == index ? Neon.line : Color.white.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            timer.deleteSplit(raceID: raceID, index: index)
                            selected = nil
                        } label: {
                            Label("Delete finish \(index + 1)", systemImage: "trash")
                        }
                    }
                }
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
