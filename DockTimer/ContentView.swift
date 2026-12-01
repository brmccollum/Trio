import SwiftUI

enum TimerMode: String, CaseIterable {
    case stopwatch = "Stopwatch"
    case video = "Video"
}

private struct ReviewTarget: Identifiable {
    let id: UUID
}

struct ContentView: View {
    @StateObject private var timer = RaceTimer()
    @StateObject private var camera = VideoRecorder()
    @AppStorage("timerMode") private var mode: TimerMode = .stopwatch
    @State private var showHistory = false
    @State private var review: ReviewTarget?
    @AppStorage("finishLine") private var finishLine = FinishLine()
    @StateObject private var link = StartLink()
    @StateObject private var signal = StartSignal()
    @State private var showLink = false
    @State private var adjusting: ReviewTarget?

    var body: some View {
        GeometryReader { geo in
            if mode == .video {
                VStack(spacing: 0) {
                    header
                    // The camera fills everything below the header; the pad is glass laid over it.
                    ZStack(alignment: .bottom) {
                        cameraPanel
                        glassPad
                            .frame(height: geo.size.height * 0.36)
                            .padding(10)
                        FinishLineOverlay(line: $finishLine, videoSize: camera.videoSize,
                                          editable: timer.phase != .running && camera.status == .ready)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    header
                    splitList
                    pad.frame(height: geo.size.height * 0.5)
                }
            }
        }
        .defersSystemGestures(on: .bottom)
        .sheet(isPresented: $showHistory) {
            HistoryView(timer: timer)
        }
        .fullScreenCover(item: $review) { target in
            VideoReviewView(timer: timer, raceID: target.id)
        }
        .sheet(isPresented: $showLink) {
            LinkSheet(link: link)
        }
        .sheet(item: $adjusting) { target in
            AdjustStartView(timer: timer, raceID: target.id)
        }
        // The phone at the start line becomes one big START button.
        .fullScreenCover(isPresented: Binding(
            get: { link.role == .starter },
            set: { if !$0 { link.end() } }
        )) {
            StarterView(link: link)
        }
        .onAppear {
            if mode == .video { camera.startPreview() }
            link.onRemoteStart = { start in remoteStart(at: start) }
            link.onRemoteCancel = { falseStart() }
        }
        .onChange(of: mode) { newMode in
            if newMode == .video { camera.startPreview() } else { camera.stopPreview() }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Picker("Mode", selection: $mode) {
                    ForEach(TimerMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(timer.phase != .idle)
                Button {
                    showLink = true
                } label: {
                    Image(systemName: link.role == .finish ? "link.circle.fill" : "link")
                        .font(.title3)
                        .foregroundColor(link.role == .finish ? (link.peerLinked ? .green : .orange) : .accentColor)
                }
                .accessibilityLabel("Link a starter phone")
            }
            if link.role == .finish {
                LinkStatus(link: link)
            }

            TimelineView(.animation(paused: timer.phase != .running)) { _ in
                Text(formatTime(timer.elapsed()))
                    .font(.system(size: mode == .video ? 46 : 68, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
            if let race = timer.current, timer.phase != .idle {
                startNote(race)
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
                    // The phone calls the start itself and starts the clock on the horn.
                    StartSignalButton(signal: signal, height: mode == .video ? 46 : 56) { goUptime in
                        handleTap(goUptime, fromSignal: true)
                    }
                case .running:
                    // Hold, not tap, so a stray touch or a raindrop can't end the race.
                    controlLabel("Hold to STOP", color: .red)
                        .onLongPressGesture(minimumDuration: 0.6) { stopRace() }
                case .stopped:
                    if let race = timer.current, race.video != nil || camera.isSaving {
                        Button {
                            review = ReviewTarget(id: race.id)
                        } label: {
                            controlLabel(camera.isSaving ? "Saving…" : "Review", color: .orange)
                        }
                        .disabled(camera.isSaving)
                    }
                    Button {
                        timer.reset()
                    } label: {
                        controlLabel("Reset", color: .blue)
                    }
                    // Resetting before the video is closed would lose it.
                    .disabled(camera.isSaving)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    /// Where the start came from, and a way to correct it once the race is over.
    @ViewBuilder
    private func startNote(_ race: Race) -> some View {
        HStack(spacing: 8) {
            if race.linkedStart == true {
                Label("Started from the start line", systemImage: "link")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.green)
            }
            if let adjust = race.startAdjust, adjust != 0 {
                Text(String(format: "start %+.2f s", adjust))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundColor(.orange)
            }
            if timer.phase == .stopped {
                Button {
                    adjusting = ReviewTarget(id: race.id)
                } label: {
                    Label("Adjust start", systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.semibold))
                }
            }
        }
    }

    private func remoteStart(at start: Double) {
        let began = timer.remoteStart(at: start)
        if began, mode == .video, camera.status == .ready, let race = timer.current {
            camera.startRecording(raceID: race.id)
        }
    }

    /// The starter called a false start: drop the race (and its video) if nobody has finished yet.
    private func falseStart() {
        guard timer.phase == .running, timer.current?.splits.isEmpty ?? true else { return }
        if camera.isRecording {
            camera.stopRecording { recording in
                if let recording { Store.deleteVideo(recording.file) }
            }
        }
        timer.discardCurrent()
    }

    private func stopRace() {
        timer.stop()
        guard camera.isRecording else { return }
        // Video frames are placed on the race clock using the start as it stands now, after any
        // correction from the starter phone.
        let raceStart = timer.startTime
        camera.stopRecording { recording in
            guard let recording else { return }
            timer.attachVideo(raceID: recording.raceID, file: recording.file,
                              start: recording.firstFrame - raceStart, line: finishLine)
            // Straight to the finish frames, if that race is still the one on screen.
            if timer.current?.id == recording.raceID {
                review = ReviewTarget(id: recording.raceID)
            }
        }
    }

    private func controlLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.title3.weight(.bold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: mode == .video ? 46 : 56)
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

    // MARK: Video mode

    private var cameraPanel: some View {
        ZStack {
            Color.black
            switch camera.status {
            case .ready:
                CameraPreview(session: camera.session)
                    .allowsHitTesting(false)
            case .off, .starting:
                ProgressView().tint(.white)
            case .noPermission:
                cameraMessage("Camera access is off. Turn it on in Settings > Dock Timer. The stopwatch still works.")
            case .noCamera:
                cameraMessage("No camera on this device. The stopwatch still works.")
            case .failed(let reason):
                cameraMessage("\(reason) The stopwatch still works.")
            }
        }
        .overlay(alignment: .topLeading) { cameraBadge }
        .overlay(alignment: .topTrailing) { lastFinish }
        .clipped()
    }

    private func cameraMessage(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundColor(.white)
            .multilineTextAlignment(.center)
            .padding()
    }

    @ViewBuilder
    private var cameraBadge: some View {
        if camera.isRecording {
            badge("● REC \(Int(camera.frameRate)) fps", color: .red)
        } else if camera.isSaving {
            badge("Saving video…", color: .orange)
        } else if camera.status == .ready, timer.phase == .idle {
            badge("\(Int(camera.frameRate)) fps · records from START", color: .black.opacity(0.6))
        }
    }

    @ViewBuilder
    private var lastFinish: some View {
        if let splits = timer.current?.splits, let last = splits.last {
            badge("\(splits.count) · \(formatTime(last))", color: .black.opacity(0.6))
                .font(.system(size: 22, weight: .bold, design: .monospaced))
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundColor(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .padding(8)
    }

    private var pad: some View {
        let label: String
        let color: UIColor
        switch timer.phase {
        case .idle: label = signalWord ?? "START"; color = .systemGreen
        case .running: label = "TAP"; color = .systemOrange
        case .stopped: label = "STOPPED"; color = .systemGray
        }
        return TapPad(color: color) { timestamp in
            handleTap(timestamp)
        }
        .overlay(
            Text(label)
                .font(.system(size: 64, weight: .black))
                .foregroundColor(.black.opacity(0.7))
                .allowsHitTesting(false)
        )
    }
}

extension ContentView {
    /// While Ready · Set · Go is running, the pad shows the call instead of START.
    fileprivate var signalWord: String? {
        switch signal.stage {
        case .idle: return nil
        case .ready: return "READY"
        case .set: return "SET"
        case .go: return "GO"
        }
    }

    fileprivate func handleTap(_ timestamp: TimeInterval, fromSignal: Bool = false) {
        let starting = timer.phase == .idle
        // During Ready · Set · Go the horn starts the race; a pad tap mustn't jump it.
        if starting, signal.isRunning, !fromSignal { return }
        timer.tap(eventUptime: timestamp)
        if starting, mode == .video, camera.status == .ready, let race = timer.current {
            camera.startRecording(raceID: race.id)
        }
    }

    /// Video mode's pad: the same raw-touch surface, but see-through glass over the camera.
    fileprivate var glassPad: some View {
        let label: String
        let tint: Color
        switch timer.phase {
        case .idle: label = signalWord ?? "START"; tint = .green
        case .running: label = "TAP"; tint = .orange
        case .stopped: label = "STOPPED"; tint = .gray
        }
        return TapPad(color: .clear) { timestamp in
            handleTap(timestamp)
        }
        .liquidBackground(tint: tint, cornerRadius: 32)
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(
            Text(label)
                .font(.system(size: 56, weight: .black))
                .foregroundColor(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.5), radius: 6)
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
