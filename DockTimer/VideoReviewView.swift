import AVFoundation
import CoreLocation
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
    private var queuedSeek: (time: CMTime, exact: Bool)?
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

    /// The race's start was moved (Start page): every frame's race time moves with it.
    func moveStart(to videoStart: Double) {
        guard videoStart != self.videoStart else { return }
        self.videoStart = videoStart
        objectWillChange.send()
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

    /// `exact: false` lets the player show the nearest quick-to-decode picture, for fast scrolling;
    /// call again with `exact: true` when the finger lifts.
    func show(frame i: Int, exact: Bool = true) {
        guard !frames.isEmpty else { return }
        stopPlayback()
        index = min(max(0, i), frames.count - 1)
        seek(frames[index], exact: exact)
    }

    func frameIndex(forRaceTime t: Double) -> Int {
        nearestFrame(toFileSeconds: t - videoStart + (frames.first?.seconds ?? 0))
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
    private func seek(_ time: CMTime, exact: Bool = true) {
        if seeking {
            queuedSeek = (time, exact)
            return
        }
        seeking = true
        let tolerance = exact ? CMTime.zero : CMTime(value: 1, timescale: 4)
        player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if let next = self.queuedSeek {
                    self.queuedSeek = nil
                    self.seek(next.time, exact: next.exact)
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
    /// From the timer's own review only: starts the next race from this page (given the touch's timestamp).
    var onStartNext: ((TimeInterval) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scrubber = FrameScrubber()
    @AppStorage("finishLine") private var defaultLine = FinishLine()
    @State private var selected: Int?
    @State private var dragStartFrame: Int?
    @State private var zoom: CGFloat = 1
    @State private var zoomAtPinchStart: CGFloat = 1
    /// Zoomed in, a drag slides the picture around instead of jogging frames.
    @State private var pan: CGSize = .zero
    @State private var panAtDragStart: CGSize?
    @State private var areaSize: CGSize = .zero
    @State private var clip: ClipState = .idle
    @State private var shareItem: SharedClip?
    @State private var scrubbingTimeline = false
    @State private var adjustingStart = false
    @AppStorage("clipSeconds") private var clipSeconds = 2.0
    @AppStorage("clipSlowdown") private var clipSlowdown = 4.0
    @AppStorage("labsOn") private var labsOn = false
    @AppStorage("labsTagging") private var labsTagging = false
    @AppStorage("roster") private var rosterStored = ""

    private struct SharedClip: Identifiable {
        let id = UUID()
        let url: URL
    }

    private enum ClipState: Equatable {
        case idle, saving, saved
        case failed(String)
    }

    private var race: Race? { timer.race(id: raceID) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let race, let file = race.video {
                GeometryReader { screen in
                    // On its side the picture keeps the full height and the controls go down the right.
                    if screen.size.width > screen.size.height {
                        HStack(spacing: 0) {
                            videoArea(race, file: file)
                            VStack(spacing: 0) {
                                ScrollView { controls(race) }
                                bottomBar
                            }
                            .frame(width: min(360, screen.size.width * 0.42))
                        }
                    } else {
                        VStack(spacing: 0) {
                            videoArea(race, file: file)
                            controls(race)
                            bottomBar
                        }
                    }
                }
                .onChange(of: race.videoStart) { start in
                    scrubber.moveStart(to: start ?? 0)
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
        .sheet(item: $shareItem) { item in
            ActivityView(items: [item.url])
        }
        .sheet(isPresented: $adjustingStart) {
            AdjustStartView(timer: timer, raceID: raceID)
                .environment(\.colorScheme, .light)
        }
    }

    // MARK: Picture

    private func lineBinding(_ race: Race) -> Binding<FinishLine> {
        Binding(
            get: { race.line ?? defaultLine },
            set: { timer.setLine(raceID: raceID, line: $0) }
        )
    }

    /// Where zooming is centred: the middle of the finish line, as a fraction of the video area.
    private func zoomAnchor(_ race: Race) -> UnitPoint {
        let rect = AVMakeRect(aspectRatio: scrubber.videoSize, insideRect: CGRect(origin: .zero, size: areaSize))
        let mid = (race.line ?? defaultLine).midpoint
        return UnitPoint(x: (rect.minX + rect.width * mid.x) / max(areaSize.width, 1),
                         y: (rect.minY + rect.height * mid.y) / max(areaSize.height, 1))
    }

    /// Keeps a slide inside the zoomed picture, so it can't be dragged off the screen.
    private func limited(_ wanted: CGSize, anchor: UnitPoint, in size: CGSize) -> CGSize {
        guard zoom > 1 else { return .zero }
        let extra = zoom - 1
        return CGSize(
            width: min(max(wanted.width, -(1 - anchor.x) * size.width * extra), anchor.x * size.width * extra),
            height: min(max(wanted.height, -(1 - anchor.y) * size.height * extra), anchor.y * size.height * extra))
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
            .offset(limited(pan, anchor: anchor, in: geo.size))
            .onAppear { areaSize = geo.size }
            .onChange(of: geo.size) { areaSize = $0 }
        }
        .clipped()
        .contentShape(Rectangle())
        // Unzoomed: drag sideways to jog, about one frame per 6 points. Zoomed in: drag to slide the picture.
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { drag in
                    if zoom > 1 {
                        let start = panAtDragStart ?? limited(pan, anchor: zoomAnchor(race), in: areaSize)
                        panAtDragStart = start
                        pan = limited(CGSize(width: start.width + drag.translation.width,
                                             height: start.height + drag.translation.height),
                                      anchor: zoomAnchor(race), in: areaSize)
                    } else {
                        let start = dragStartFrame ?? scrubber.index
                        dragStartFrame = start
                        scrubber.show(frame: start + Int(drag.translation.width / 6))
                    }
                }
                .onEnded { _ in
                    dragStartFrame = nil
                    panAtDragStart = nil
                }
        )
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged {
                    zoom = min(max(1, zoomAtPinchStart * $0), 8)
                    if zoom == 1 { pan = .zero }
                }
                .onEnded { _ in zoomAtPinchStart = zoom }
        )
        .onTapGesture(count: 2) {
            withAnimation(.easeOut(duration: 0.2)) {
                zoom = zoom > 1 ? 1 : 3
                pan = .zero
            }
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
            toast("Making a slow-motion clip…")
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

    private var speedName: String { clipSlowdown >= 8 ? "⅛" : "¼" }

    /// Makes a slow-motion clip of the seconds either side of the frame on screen,
    /// with the race clock and the neon finish line drawn on every frame, then hands it on.
    private func makeClip(file: String, then use: @escaping (URL) async throws -> Void) {
        guard let race, !scrubber.frames.isEmpty else { return }
        scrubber.pause()
        let line = race.line ?? defaultLine
        let center = scrubber.assetTime
        let zero = scrubber.raceTimeAtAssetZero
        let seconds = clipSeconds
        let slowdown = clipSlowdown
        clip = .saving
        Task {
            let name = "Finish \(formatTime(zero + center).replacingOccurrences(of: ":", with: "-"))"
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).mov")
            do {
                try await ClipExporter.export(source: Store.videoURL(file), center: center,
                                              before: seconds, after: seconds, slowdown: slowdown,
                                              raceTimeAtZero: zero,
                                              line: (CGPoint(x: line.x1, y: line.y1), CGPoint(x: line.x2, y: line.y2)),
                                              metadata: clipTags(race, clipStart: zero + max(0, center - seconds),
                                                                 slowdown: slowdown),
                                              to: output)
                try await use(output)
            } catch {
                clip = .failed(error.localizedDescription)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if clip != .saving { clip = .idle }
            }
        }
    }

    /// Labs: GPS and exact-time tags for a clip, when the race was tagged.
    private func clipTags(_ race: Race, clipStart: Double, slowdown: Double) -> [AVMetadataItem] {
        guard labsOn, labsTagging, let start = race.startUTC else { return [] }
        let place = race.latitude.flatMap { lat in race.longitude.map { lon in
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), altitude: race.altitude ?? 0,
                       horizontalAccuracy: race.locationAccuracy ?? -1, verticalAccuracy: -1, timestamp: race.startedAt)
        } }
        var details = RaceExport.details(race)
        details["clip"] = ["startRaceSeconds": clipStart, "startClockTime": RaceExport.iso(start + clipStart),
                           "slowdown": slowdown]
        return RaceExport.videoMetadata(location: place, created: start + clipStart, details: details)
    }

    private func saveClip(file: String) {
        makeClip(file: file) { url in
            try await PhotoSaver.save(video: url)
            try? FileManager.default.removeItem(at: url)
            clip = .saved
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if clip == .saved { clip = .idle }
        }
    }

    private func shareClip(file: String) {
        makeClip(file: file) { url in
            clip = .idle
            shareItem = SharedClip(url: url)
        }
    }

    /// True while a race started from this page is on the water (this page is still the race before it).
    private var nextRunning: Bool { timer.phase == .running && timer.current?.id != raceID }

    /// Along the bottom, under the thumbs: Done, and the start of the next race.
    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Text(nextRunning ? "Timer" : "Done")
                    .font(.title3.weight(.bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: onStartNext == nil ? .infinity : 120, minHeight: 56)
                    .liquidBackground(tint: nextRunning ? .red : .black, cornerRadius: 18)
            }
            .accessibilityIdentifier("reviewDone")
            if let onStartNext {
                if nextRunning {
                    // The next race is running and being filmed; this page still edits the one before.
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        VStack(spacing: 0) {
                            Text("Next race running").font(.caption.weight(.bold))
                            Text(formatTime(timer.elapsed())).font(.title3.weight(.black).monospacedDigit())
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .liquidBackground(tint: .red, cornerRadius: 18)
                    }
                    .accessibilityIdentifier("nextRunning")
                } else {
                    // Fires on finger-down with the touch's own timestamp, like the big pad on the timer.
                    TapPad(color: .systemGreen, acceptsKeyboard: false) { timestamp in
                        onStartNext(timestamp)
                    }
                    .overlay(
                        Text("START next race")
                            .font(.title3.weight(.black))
                            .foregroundColor(.black.opacity(0.75))
                            .allowsHitTesting(false)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityElement()
                    .accessibilityLabel("START next race")
                    .accessibilityIdentifier("startNext")
                    .accessibilityAddTraits(.isButton)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private func topBar(file: String) -> some View {
        HStack {
            Button {
                adjustingStart = true
            } label: {
                Label("Start", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .liquidBackground(tint: .black, cornerRadius: 20)
            }
            if zoom > 1 {
                Text("\(String(format: "%.1f", zoom))×")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .liquidBackground(tint: .black, cornerRadius: 14)
            }
            Spacer()
            // Tap saves; press and hold to choose clip length and speed.
            Menu {
                Section("Seconds each side of the frame") {
                    ForEach([1.0, 2.0, 3.0], id: \.self) { value in
                        Button {
                            clipSeconds = value
                        } label: {
                            Label("±\(Int(value)) s", systemImage: clipSeconds == value ? "checkmark" : "")
                        }
                    }
                }
                Section("Speed") {
                    Button {
                        clipSlowdown = 4
                    } label: {
                        Label("¼ speed", systemImage: clipSlowdown == 4 ? "checkmark" : "")
                    }
                    Button {
                        clipSlowdown = 8
                    } label: {
                        Label("⅛ speed", systemImage: clipSlowdown == 8 ? "checkmark" : "")
                    }
                }
            } label: {
                Label(clip == .saving ? "Saving…" : "Save ±\(Int(clipSeconds)) s \(speedName)",
                      systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .liquidBackground(tint: Neon.line, cornerRadius: 20)
            } primaryAction: {
                saveClip(file: file)
            }
            .disabled(clip == .saving || scrubber.frames.isEmpty)
            Menu {
                Button {
                    shareClip(file: file)
                } label: {
                    Label("Clip with finish line (±\(Int(clipSeconds)) s, \(speedName) speed)", systemImage: "film")
                }
                ShareLink(item: Store.videoURL(file)) {
                    Label("Whole race video (no line)", systemImage: "video")
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .liquidBackground(tint: .black, cornerRadius: 20)
            } primaryAction: {
                shareClip(file: file)
            }
            .disabled(clip == .saving || scrubber.frames.isEmpty)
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
            timeline(race)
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
            tapNote(race)
            nameRow(race)
            finishChips(race)
        }
        .disabled(scrubber.frames.isEmpty)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The whole race video end to end, with a pink tick at each finish. Drag to fly through it;
    /// it settles on the exact frame when you let go.
    private func timeline(_ race: Race) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let mid = geo.size.height / 2
            let last = CGFloat(max(scrubber.frames.count - 1, 1))
            let x: (Int) -> CGFloat = { width * CGFloat($0) / last }
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: width, height: 6)
                    .position(x: width / 2, y: mid)
                ForEach(Array(race.splits.enumerated()), id: \.offset) { index, time in
                    Capsule()
                        .fill(Neon.line)
                        .frame(width: 3, height: selected == index ? 26 : 18)
                        .shadow(color: Neon.line, radius: 3)
                        .position(x: x(scrubber.frameIndex(forRaceTime: time)), y: mid)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: scrubbingTimeline ? 26 : 20, height: scrubbingTimeline ? 26 : 20)
                    .shadow(radius: 3)
                    .position(x: x(scrubber.index), y: mid)
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        scrubbingTimeline = true
                        let fraction = min(max(0, drag.location.x / max(width, 1)), 1)
                        scrubber.show(frame: Int((fraction * last).rounded()), exact: false)
                    }
                    .onEnded { _ in
                        scrubbingTimeline = false
                        scrubber.show(frame: scrubber.index, exact: true)
                    }
            )
        }
        .frame(height: 34)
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

    /// Names to put on the chosen finish: the ones heard during the race first, then the rest of the
    /// roster. One tap names the finish and moves on to the next one without a name.
    @ViewBuilder
    private func nameRow(_ race: Race) -> some View {
        let heard = race.racers ?? []
        let all = heard + Roster.names(rosterStored).filter { !heard.contains($0) }
        if let selected, race.splits.indices.contains(selected), !all.isEmpty {
            let ledger = race.ledgerNames
            let used = Set(ledger)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Text("#\(selected + 1) is")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.gray)
                    ForEach(all.filter { !used.contains($0) || $0 == ledger[selected] }, id: \.self) { name in
                        let mine = ledger[selected] == name
                        Button {
                            timer.setName(raceID: raceID, index: selected, name: mine ? "" : name)
                            guard !mine, let now = timer.race(id: raceID) else { return }
                            // On to the next finish without a name.
                            if let next = now.splits.indices.first(where: { $0 > selected && now.ledgerNames[$0].isEmpty }) {
                                self.selected = next
                                scrubber.show(raceTime: now.splits[next])
                            }
                        } label: {
                            Text(name)
                                .font(.footnote.weight(.bold))
                                .foregroundColor(mine ? .black : .white)
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(mine ? Color.green : (heard.contains(name) ? Color.blue.opacity(0.6) : Color.white.opacity(0.14)))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
    }

    /// For the chosen finish: how far the tap was from where the finish is now, and your usual miss
    /// across every race, with a jump to where that says this finish probably is. Changes no times.
    @ViewBuilder
    private func tapNote(_ race: Race) -> some View {
        if let selected, race.splits.indices.contains(selected) {
            let offset = race.tapOffsets[selected]
            let usual = usualTapOffset
            HStack(spacing: 8) {
                Text(Self.tapText(place: selected + 1, offset: offset, hasTaps: race.tappedSplits != nil))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if let usual {
                    Button {
                        // Where the tap was, less the usual miss.
                        scrubber.show(raceTime: race.splits[selected] + (offset ?? 0) - usual.mean)
                    } label: {
                        Text(String(format: "Usual: %.2f s %@ ›", abs(usual.mean), usual.mean >= 0 ? "late" : "early"))
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundColor(.orange)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private static func tapText(place: Int, offset: Double?, hasTaps: Bool) -> String {
        guard let offset else { return hasTaps ? "#\(place): no tap (added from video)" : "#\(place): tap not kept" }
        if abs(offset) < 0.0005 { return "#\(place): as you tapped it" }
        return String(format: "#%d: your tap was %.2f s %@", place, abs(offset), offset > 0 ? "late" : "early")
    }

    /// Your average tap miss over every finish you have moved (at least 5), late is positive.
    private var usualTapOffset: (mean: Double, count: Int)? {
        let moves = StatsView.finishMoves(timer.everyRace)
        guard moves.count >= 5 else { return nil }
        return (moves.reduce(0, +) / Double(moves.count), moves.count)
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
                        Text("\(index + 1)  \(formatTime(time))" + (race.ledgerNames[index].isEmpty ? "" : "  \(race.ledgerNames[index])"))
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

/// The system share sheet (AirDrop, Messages, Save Video, and so on).
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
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
