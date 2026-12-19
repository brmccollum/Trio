import AVFoundation
import SwiftUI

enum TimerMode: String, CaseIterable {
    case stopwatch = "Stopwatch"
    case video = "Video"
}

private struct ReviewTarget: Identifiable {
    let id: UUID
}

struct ContentView: View {
    @StateObject private var timer: RaceTimer
    @StateObject private var board: HeatBoard
    @AppStorage("labsMultiRace") private var labsMultiRace = false

    init() {
        let timer = RaceTimer()
        _timer = StateObject(wrappedValue: timer)
        _board = StateObject(wrappedValue: HeatBoard(timer: timer))
    }

    /// Labs multi-race board in place of the one-race screen.
    private var multiRace: Bool { labsOn && labsMultiRace }
    @StateObject private var camera = VideoRecorder()
    @AppStorage("timerMode") private var mode: TimerMode = .stopwatch
    @State private var showHistory = false
    @State private var review: ReviewTarget?
    @AppStorage("finishLine") private var finishLine = FinishLine()
    @StateObject private var link = StartLink()
    @StateObject private var listener = GoListener()
    /// Where the sideways notes box was dragged to, from its place at the left under the bar.
    @AppStorage("notesBoxX") private var notesBoxX = 0.0
    @AppStorage("notesBoxY") private var notesBoxY = 0.0
    @GestureState private var notesDrag: CGSize = .zero
    @ObservedObject private var sessionRecorder = SessionRecorder.shared
    @AppStorage("labsSession") private var sessionSound = false
    @StateObject private var location = LocationTracker()
    @StateObject private var clockSync = ClockSync()
    @AppStorage("labsOn") private var labsOn = false
    @AppStorage("labsTagging") private var labsTagging = false
    @AppStorage("listenForGo") private var listenForGo = false
    @AppStorage("labsVoiceNotes") private var labsVoiceNotes = false
    @AppStorage("roster") private var rosterStored = ""
    /// Labs: the virtual course, drawn over the Video screen's camera when it has marks.
    @AppStorage("course") private var course = Course()
    @AppStorage("courseOnTimer") private var courseOnTimer = true
    @StateObject private var notes = VoiceNoteTaker()
    /// Each race's sound is kept as its own file (History > Video storage).
    @AppStorage("recordSound") private var recordSound = true
    @State private var sound = RaceSound()
    @State private var showNotesHelp = false
    /// Labs: listen during the race for its title and who is in it.
    private var voiceNotes: Bool { labsOn && labsVoiceNotes }
    /// A race is on the water (either screen), so voice notes should be listening.
    private var notesListening: Bool {
        voiceNotes && (multiRace ? !board.heats.isEmpty : timer.phase == .running)
    }
    /// A short note when a "go" was heard but changed nothing.
    @State private var goNotice: String?
    @State private var showLink = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var adjusting: ReviewTarget?
    /// Video mode keeps only the seconds around the finishes (History > Video storage).
    @AppStorage("trimVideo") private var trimVideo = true
    /// The race whose video is still being saved.
    @State private var savingRace: UUID?
    /// Just after STOP the pad ignores touches, so a late tap for a boat can't start the next race.
    @State private var padLocked = false
    /// Height of the upright header, so the camera can sit right below it.
    @State private var headerHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            if multiRace {
                MultiRaceBoard(board: board, timer: timer, camera: camera, link: link, listener: listener,
                               voiceNotes: voiceNotes, mode: $mode,
                               finishLine: $finishLine, showHistory: $showHistory, showLink: $showLink)
            } else if mode == .video {
                // The camera is the whole screen, edge to edge, both ways up. The controls are glass laid
                // over it: a header (upright) or one thin bar (on its side) on top, the tap pad at the bottom.
                // One camera view for both, so turning the phone only moves the glass around.
                let wide = geo.size.width > geo.size.height
                ZStack(alignment: .top) {
                    ZStack {
                        cameraPanel(insets: EdgeInsets(
                            top: geo.safeAreaInsets.top + (wide ? Self.barHeight : headerHeight) + 10,
                            leading: geo.safeAreaInsets.leading + 8, bottom: 0,
                            trailing: geo.safeAreaInsets.trailing + 8))
                        FinishLineOverlay(line: $finishLine, videoSize: camera.videoSize,
                                          editable: timer.phase != .running && camera.status == .ready)
                        if labsOn, courseOnTimer, course.hasMarks, camera.status == .ready {
                            CourseOnCamera(course: course,
                                           onMoveLine: timer.phase == .running ? nil : { course.lineB = $0 },
                                           videoSize: camera.videoSize, fieldOfView: camera.fieldOfView,
                                           top: geo.safeAreaInsets.top + (wide ? Self.barHeight : headerHeight),
                                           bottom: geo.size.height * (wide ? 0.3 : 0.36) + 20)
                        }
                    }
                    .ignoresSafeArea()
                    VStack(spacing: 0) {
                        if wide {
                            landscapeBar(geo.size)
                        } else {
                            header
                                .liquidBackground(tint: .black, cornerRadius: 24)
                                .padding(.horizontal, 8)
                                .background(GeometryReader { box in
                                    Color.clear.preference(key: HeaderHeight.self, value: box.size.height)
                                })
                        }
                        Spacer(minLength: 0)
                        glassPad
                            .frame(height: geo.size.height * (wide ? 0.3 : 0.36))
                            .padding(wide ? 6 : 10)
                    }
                }
                .onPreferenceChange(HeaderHeight.self) { headerHeight = $0 }
            } else if geo.size.width > geo.size.height {
                landscape(geo.size)
            } else {
                VStack(spacing: 0) {
                    header
                    splitList
                    pad.frame(height: geo.size.height * 0.5)
                }
            }
        }
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size) { _ in syncFacing() }
        })
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            // The screen finishes turning a moment after the phone does.
            syncFacing()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                syncFacing()
            }
        }
        .onChange(of: turnKey) { _ in updateTurning() }
        // The review screen decodes video; don't run the 240 fps camera behind it as well.
        .onChange(of: review?.id) { open in
            if open != nil { camera.stopPreview() } else if mode == .video { camera.startPreview() }
        }
        .defersSystemGestures(on: .bottom)
        .sheet(isPresented: $showHistory) {
            HistoryView(timer: timer)
                .environment(\.courseVideoRecorder, mode == .video ? camera : nil)
        }
        .fullScreenCover(item: $review) { target in
            VideoReviewView(timer: timer, raceID: target.id, onStartNext: multiRace ? nil : { timestamp in
                // The race under review was filed at STOP. Start the next one from the instant of this touch
                // and leave this page open, so the race before can still be edited while the new one runs.
                // The camera was resting behind the review; filming begins as soon as it is back.
                guard timer.phase != .running else { return }
                padLocked = false
                if mode == .video { camera.startPreview() }
                handleTap(timestamp)
            })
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
            #if targetEnvironment(simulator)
            // Simulator tests hand over a course as a share code (launch argument -testCourse).
            if let code = UserDefaults.standard.string(forKey: "testCourse"), let given = Course.from(code: code) {
                course = given
            }
            #endif
            syncFacing()
            updateTurning()
            if mode == .video { camera.startPreview() }
            link.onRemoteStart = { start, number in
                if multiRace {
                    board.start(at: start, number: number, fromStarter: true)
                } else {
                    remoteStart(at: start)
                }
            }
            board.onFinish = { heat, place, time in link.sendFinish(race: heat.number, place: place, time: time) }
            board.onDone = { heat in link.sendResults(race: heat.number, times: heat.race.splits) }
            link.myLocation = { [weak location] in location?.last }
            link.onRemoteCancel = { number in
                if multiRace { board.cancel(number: number) } else { falseStart() }
            }
            listener.onGo = { onset, estimated in heardGo(at: onset, estimated: estimated) }
            listener.onWords = { words, stretch in heardWords(words, stretch: stretch) }
            updateListening()
            updateSound()
            updateTagging()
            WatchLink.shared.handler = { event in watchEvent(event) }
            pushWatch()
            MacSender.shared.sync(timer.history)
        }
        .onChange(of: listenForGo) { _ in updateListening() }
        .onChange(of: labsVoiceNotes) { _ in updateListening() }
        .onChange(of: labsMultiRace) { on in
            CrashLog.note("multi-race \(on), mode \(mode.rawValue), camera \(camera.status), listener \(listener.state), link \(link.role)")
            updateListening()
        }
        .onChange(of: mode) { new in CrashLog.note("mode \(new.rawValue)") }
        .onChange(of: showHistory) { open in
            CrashLog.note("history \(open)")
            pauseCamera(open || showLink)
        }
        .onChange(of: showLink) { open in
            CrashLog.note("link sheet \(open)")
            pauseCamera(open || showHistory)
        }
        .onChange(of: camera.status) { status in CrashLog.note("camera \(status)") }
        .onChange(of: listener.state) { state in CrashLog.note("listener \(state)") }
        .onChange(of: board.heats.count) { _ in updateListening() }
        .onChange(of: labsOn) { _ in
            updateTagging()
            updateListening()
        }
        .onChange(of: labsTagging) { _ in updateTagging() }
        .onChange(of: timer.phase) { _ in
            updateListening()
            updateSound()
            pushWatch()
        }
        .onChange(of: timer.current?.splits) { _ in pushWatch() }
        .onChange(of: timer.current?.racers) { _ in pushWatch() }
        // Labs: videos go to the paired Mac by themselves, but never start a send mid-race.
        .onChange(of: timer.history) { races in
            if timer.phase != .running, board.heats.isEmpty { MacSender.shared.sync(races) }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active, timer.phase != .running, board.heats.isEmpty { MacSender.shared.sync(timer.history) }
        }
        .onChange(of: mode) { newMode in
            // The mode can change mid-race. Filming carries on behind the stopwatch (stopPreview never
            // cuts a recording), and a race started on the stopwatch is filmed from the switch to Video.
            if newMode == .video { camera.startPreview() } else { camera.stopPreview() }
            filmIfRacing()
            updateListening()
        }
        .onChange(of: camera.status) { _ in filmIfRacing() }
    }

    // MARK: Landscape

    private static let barHeight: CGFloat = 58

    /// Video mode on its side: everything in one thin bar across the top, so the picture keeps the screen.
    private func landscapeBar(_ size: CGSize) -> some View {
        // How far the notes box may be dragged: across to the right edge, and down to just above the pad.
        let farRight = max(0, Double(size.width) - 350 - 16)
        let farDown = max(0, Double(size.height) * 0.7 - Double(Self.barHeight) - 34 - 110)
        let x = min(max(0, notesBoxX + Double(notesDrag.width)), farRight)
        let y = min(max(0, notesBoxY + Double(notesDrag.height)), farDown)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                modeRow.frame(width: 240)
                clockText(size: 30).frame(width: 130)
                controlButtons
            }
            .frame(height: Self.barHeight - 8)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .liquidBackground(tint: .black, cornerRadius: 20)
            // Notes about this race sit under the bar. They start on the left; drag the box to wherever
            // it is clear of the boats (it stays where it is put).
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    linkLines
                    raceLines
                }
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white.opacity(0.6))
            }
            .frame(maxWidth: 330, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .liquidBackground(tint: .black, cornerRadius: 12)
            .opacity(showsRaceLines ? 1 : 0)
            .accessibilityIdentifier("notesBox")
            // Below the camera's "REC 240 fps" badge, which sits right under the bar.
            .padding(.top, 34)
            .offset(x: x, y: y)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($notesDrag) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        notesBoxX = min(max(0, notesBoxX + Double(value.translation.width)), farRight)
                        notesBoxY = min(max(0, notesBoxY + Double(value.translation.height)), farDown)
                    }
            )
        }
    }

    /// Stopwatch on its side: controls and the finish list on the left, the tap pad filling the rest.
    private func landscape(_ size: CGSize) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                splitList
            }
            .frame(width: min(380, size.width * 0.46))
            pad
        }
    }

    /// Everything turns with the phone except the multi-race board and the starter screen. Sheets turn too:
    /// forcing them upright made the screen spin every time History or a review opened from a sideways race.
    private var mayTurn: Bool { !multiRace && link.role != .starter }

    /// Whether there is anything to say under the sideways bar (an empty glass box would just hide water).
    private var showsRaceLines: Bool {
        if voiceNotes || link.role == .finish || (timer.recovered && timer.phase == .running) { return true }
        guard let race = timer.current, timer.phase != .idle else { return false }
        return race.heardGo == true || race.linkedStart == true || (race.startAdjust ?? 0) != 0
            || timer.phase == .stopped || goNotice != nil
    }

    private var turnKey: String { "\(mayTurn) \(timer.phase == .running) \(camera.isRecording)" }

    /// A running race holds the screen the way it started, so the video stays one way up.
    private func updateTurning() {
        if !mayTurn {
            OrientationLock.set(.portrait)
        } else if timer.phase == .running || camera.isRecording {
            switch OrientationLock.facing {
            case .landscapeLeft: OrientationLock.set(.landscapeLeft)
            case .landscapeRight: OrientationLock.set(.landscapeRight)
            default: OrientationLock.set(.portrait)
            }
        } else {
            OrientationLock.set(.allButUpsideDown)
        }
    }

    /// The 240 fps camera rests while History or the link page covers it (never mid-recording):
    /// less heat, and nothing fighting the page for the phone.
    private func pauseCamera(_ covered: Bool) {
        guard mode == .video, review == nil else { return }
        if covered { camera.stopPreview() } else { camera.startPreview() }
    }

    /// Turns the camera picture with the screen.
    private func syncFacing() {
        switch OrientationLock.facing {
        case .landscapeLeft: camera.setOrientation(.landscapeLeft)
        case .landscapeRight: camera.setOrientation(.landscapeRight)
        default: camera.setOrientation(.portrait)
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            modeRow
            linkLines
            clockText(size: mode == .video ? 46 : 68)
            raceLines
            controlButtons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var modeRow: some View {
            HStack(spacing: 10) {
                Picker("Mode", selection: $mode) {
                    ForEach(TimerMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Button {
                    showLink = true
                } label: {
                    Image(systemName: link.role == .finish ? "link.circle.fill" : "link")
                        .font(.title3)
                        .foregroundColor(link.role == .finish ? (link.peerLinked ? .green : .orange) : .accentColor)
                }
                .accessibilityLabel("Link a starter phone")
                if labsOn {
                    // One tap to the multi-race board and back (same switch as in Labs).
                    Button {
                        if timer.phase == .stopped { resetRace() }
                        labsMultiRace = true
                    } label: {
                        Image(systemName: "square.grid.2x2").font(.title3)
                    }
                    .disabled(timer.phase == .running)
                    .accessibilityLabel("Switch to several races at once")
                }
            }
    }

    @ViewBuilder
    private var linkLines: some View {
            if link.role == .finish {
                LinkStatus(link: link)
            }
            if mode == .stopwatch, camera.isRecording {
                Text("● still filming. Switch to Video to see the camera.")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.red)
            }
    }

    private func clockText(size: CGFloat) -> some View {
            TimelineView(.animation(paused: timer.phase != .running)) { _ in
                Text(formatTime(timer.elapsed()))
                    .font(.system(size: size, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
            }
    }

    @ViewBuilder
    private var raceLines: some View {
            if let race = timer.current, timer.phase != .idle,
               race.heardGo == true || race.linkedStart == true || (race.startAdjust ?? 0) != 0
                || timer.phase == .stopped || goNotice != nil {
                startNote(race)
            }
            if timer.recovered, timer.phase == .running {
                Label("Picked up where it left off. The clock runs from the real start.", systemImage: "arrow.clockwise")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if voiceNotes {
                notesLine(timer.phase == .idle ? nil : timer.current)
            }
            if (labsOn && sessionSound) || sessionRecorder.isRecording {
                SessionLine()
            }
    }

    private var controlButtons: some View {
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
                    if mode == .video {
                        listenButton
                    } else {
                        controlLabel("Reset", color: .gray).opacity(0.3)
                    }
                case .running:
                    Button {
                        stopRace()
                    } label: {
                        controlLabel("STOP", color: .red)
                    }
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
                        resetRace()
                    } label: {
                        controlLabel("Reset", color: .blue)
                    }
                }
            }
    }

    /// Where the start is, in plain words, and one button to the Start page where it can all be changed.
    @ViewBuilder
    private func startNote(_ race: Race) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = race.startDescription {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: race.goEstimated == true ? "ear.trianglebadge.exclamationmark" : "ear.fill")
                    Text(message)
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundColor(race.goEstimated == true ? .orange : .green)
            }
            if let notice = goNotice {
                Text(notice)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            if race.linkedStart == true {
                Label("Started from the start line", systemImage: "link")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.green)
            }
            if race.goSound == nil, let adjust = race.startAdjust, adjust != 0 {
                Text(String(format: "Start adjusted by hand %+.2f s", adjust))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundColor(.orange)
            }
            if race.goSound != nil || timer.phase == .stopped {
                smallButton(race.goSound != nil ? "Hear & adjust start" : "Adjust start",
                            systemImage: "clock.arrow.circlepath") {
                    adjusting = ReviewTarget(id: race.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.gray.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func smallButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color.accentColor.opacity(0.15))
                .clipShape(Capsule())
        }
    }

    // MARK: Listen for Go

    /// Before a race: on/off for listening to the radio for "go".
    private var listenButton: some View {
        Button {
            listenForGo.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: listenForGo ? "ear.fill" : "ear")
                VStack(spacing: 1) {
                    Text(listenForGo ? "Listening for Go" : "Listen for Go")
                        .font(.headline)
                    if listenForGo {
                        Text(listenerDetail)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: mode == .video ? 46 : 56)
            .background(listenForGo ? Color.green.opacity(0.35 + Double(listener.level) * 0.65) : Color.purple)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private var listenerDetail: String {
        switch listener.state {
        case .listening: return listener.heard.isEmpty ? "say \"go\" on the radio" : "heard: \(listener.heard)"
        case .starting, .off: return "starting the microphone…"
        case .noPermission: return "allow Microphone and Speech in Settings"
        case .failed(let why): return why
        }
    }

    /// Labs voice notes: the race's spoken title and the roster names heard so far.
    private func notesLine(_ race: Race?) -> some View {
        let parts = [race?.title].compactMap { $0 } + (race?.racers ?? [])
        let waiting: String
        switch (listener.state, timer.phase) {
        case (.noPermission, _): waiting = "Voice notes: allow Microphone and Speech in Settings"
        case (.failed(let why), _): waiting = "Voice notes: \(why)"
        case (_, .idle): waiting = "Voice notes on: listens once the race starts"
        case (.listening, .running):
            waiting = Roster.names(rosterStored).isEmpty
                ? "Listening. Roster is empty: say \"add\" then a name. Tap for help."
                : "Listening: say a paddler's name, or a title like \"race one\". Tap for help."
        case (_, .running): waiting = "Voice notes: starting the microphone…"
        case (_, .stopped): waiting = "No voice notes heard"
        }
        return VStack(alignment: .leading, spacing: 2) {
            Label(parts.isEmpty ? waiting : parts.joined(separator: " · "), systemImage: "mic.fill")
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if timer.phase == .running, !listener.heard.isEmpty {
                Text("heard: \(listener.heard)").font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { showNotesHelp = true }
        .sheet(isPresented: $showNotesHelp) {
            NavigationStack { VoiceNotesHelp(heard: race?.heardNotes ?? "") }
        }
    }

    private func heardWords(_ words: [String], stretch: Int) {
        // The reaction game says "go" out loud; that is not a race start.
        guard !ReactionGameState.playing else { return }
        guard notesListening else { return }
        let roster = Roster.names(rosterStored)
        if multiRace {
            // Several races at once: what is said belongs to the newest one.
            guard let heat = board.heats.last else { return }
            if notes.hear(words, stretch: stretch, raceID: heat.id, roster: roster) {
                board.setVoiceNotes(heat.id, title: notes.found.title, racers: notes.found.racers, heard: notes.heard)
            }
        } else if let race = timer.current {
            if notes.hear(words, stretch: stretch, raceID: race.id, roster: roster) {
                timer.setVoiceNotes(raceID: race.id, title: notes.found.title, racers: notes.found.racers,
                                    heard: notes.heard)
            }
        }
    }

    /// Records the sound of the race from START to STOP.
    private func updateSound() {
        guard recordSound, !multiRace, timer.phase == .running, let race = timer.current else {
            sound.stop()
            return
        }
        sound.start(raceID: race.id) { file, startedAt in
            timer.attachSound(raceID: race.id, file: file, startedAt: startedAt)
        }
    }

    /// Listens before the race, and for a few seconds after a hand START so the "go" can correct it.
    /// With Labs voice notes on, keeps listening for the whole race.
    private func updateListening() {
        let wanted = listenForGo && mode == .video && !multiRace && (timer.phase == .idle || (timer.phase == .running
            && (timer.current?.splits.isEmpty ?? false) && Clock.continuous() - timer.startTime < 4))
        listener.extraPhrases = voiceNotes ? VoiceNotes.phrases(roster: Roster.names(rosterStored)) : []
        if wanted || notesListening {
            listener.start()
            if wanted, timer.phase == .running {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    updateListening()
                }
            }
        } else if listener.state != .off {
            listener.stop()
        }
    }

    /// "Go" heard on the radio: start the clock at the instant the word began, or move a hand START to it.
    private func heardGo(at onsetUptime: TimeInterval, estimated: Bool) {
        // The reaction game says "go" out loud; that is not a race start.
        guard !ReactionGameState.playing else { return }
        let start = Clock.continuousTime(forEventUptime: onsetUptime)
        switch timer.phase {
        case .idle:
            guard listenForGo, mode == .video, !multiRace else { return }
            goNotice = nil
            remoteStart(at: start, heardGo: true, estimated: estimated)
        case .running:
            // Voice notes keep the microphone on all race; a "go" only counts if Listen for Go is on.
            guard listenForGo, mode == .video, !multiRace else { return }
            // Only straight after the start, and only if no one has finished: a "go" shouted mid-race
            // must not move anything.
            guard timer.current?.splits.isEmpty ?? false,
                  Clock.continuous() - timer.startTime < 5,
                  abs(start - timer.startTime) < 3 else {
                if voiceNotes, Clock.continuous() - timer.startTime >= 5 { return }
                showNotice("Heard \"go\" on the radio, but the race was already going, so nothing was changed.")
                return
            }
            // A tap followed by a "go" estimate would make things worse; keep the tap.
            if estimated, timer.current?.heardGo != true {
                showNotice("Heard \"go\", but couldn't tell exactly when it started, so your tap was kept.")
                return
            }
            timer.remoteStart(at: start, heardGo: true, estimated: estimated)
        case .stopped:
            return
        }
        guard let raceID = timer.current?.id else { return }
        let name = "\(raceID.uuidString).caf"
        Task { @MainActor in
            if let offset = await listener.saveSound(around: onsetUptime, to: Store.soundURL(name)) {
                // Place the clip on the race clock as it stands now (after any move to the "go").
                let clipStart = Clock.continuousTime(forEventUptime: onsetUptime - offset)
                    - (timer.current?.id == raceID ? timer.startTime : Clock.continuousTime(forEventUptime: onsetUptime))
                timer.attachGoSound(raceID: raceID, file: name, offset: offset, clipStart: clipStart)
            }
        }
    }

    private func showNotice(_ text: String) {
        goNotice = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if goNotice == text { goNotice = nil }
        }
    }

    /// START, a finish or STOP from the Apple Watch tap pad.
    private func watchEvent(_ event: WatchLink.Event) {
        guard !multiRace else { return }
        switch event {
        case .start(let time):
            if timer.phase == .stopped { resetRace() }
            if timer.phase == .idle { remoteStart(at: time, linked: false) }
        case .finish(let time):
            timer.finish(at: time)
        case .stop:
            if timer.phase == .running { stopRace() }
        }
    }

    /// Shows the watch where the race stands.
    private func pushWatch() {
        let phase: String
        switch timer.phase {
        case .idle: phase = "idle"
        case .running: phase = "running"
        case .stopped: phase = "stopped"
        }
        WatchLink.shared.push(phase: phase,
                              startWall: timer.phase == .running ? Date().timeIntervalSince1970 - timer.elapsed() : nil,
                              splits: timer.current?.splits ?? [], names: timer.current?.ledgerNames ?? [])
    }

    private func remoteStart(at start: Double, heardGo: Bool = false, estimated: Bool = false, linked: Bool = true) {
        let began = timer.remoteStart(at: start, heardGo: heardGo, estimated: estimated, linked: linked)
        guard began else { return }
        let tags = tagStart()
        // Labs: the starter phone's position marks the start line, for the course length.
        if tagging, !heardGo, let race = timer.current, let there = link.peerLocation {
            timer.setStartLine(raceID: race.id, latitude: there.coordinate.latitude,
                               longitude: there.coordinate.longitude, accuracy: there.horizontalAccuracy)
        }
        if mode == .video, camera.status == .ready, let race = timer.current {
            camera.startRecording(raceID: race.id, metadata: tags)
        }
    }

    /// The starter called a false start: drop the race (and its video) if nobody has finished yet.
    private func falseStart() {
        guard timer.phase == .running, timer.current?.splits.isEmpty ?? true else { return }
        if camera.isRecording {
            camera.stopRecording { recordings in
                recordings.forEach { Store.deleteVideo($0.file) }
            }
        }
        timer.discardCurrent()
    }

    /// Files the stopped race in History. A race still waiting for its video is kept even with no finishes.
    private func resetRace() {
        timer.reset(keepEmpty: timer.current.map { $0.id == savingRace } ?? false)
    }

    /// Video mode joined mid-race: start filming as soon as the camera is ready.
    private func filmIfRacing() {
        guard !multiRace, mode == .video, timer.phase == .running, camera.status == .ready,
              !camera.isRecording, let race = timer.current else { return }
        camera.startRecording(raceID: race.id)
    }

    private func stopRace() {
        timer.stop()
        padLocked = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            padLocked = false
        }
        guard camera.isRecording, let race = timer.current else {
            if mode == .video, !multiRace {
                showNotice("No video was recorded for that race: the camera was not filming. The times are kept.")
            }
            return
        }
        // Video frames are placed on the race clock using the start as it stands now, after any
        // correction from the starter phone.
        let raceStart = timer.startTime
        let line = finishLine
        let window = trimVideo ? VideoTrim.window(start: raceStart, finishes: race.splits) : nil
        savingRace = race.id
        camera.stopRecording(keep: [VideoRecorder.Keep(raceID: race.id, range: window)]) { recordings in
            if savingRace == race.id { savingRace = nil }
            guard let recording = recordings.first else {
                let free = (try? URL(fileURLWithPath: NSHomeDirectory())
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage
                let space = free.map { " Free space on this phone: " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + "." } ?? ""
                showNotice("That race's video could not be saved. The times are kept." + space)
                return
            }
            timer.attachVideo(raceID: recording.raceID, file: recording.file,
                              start: recording.firstFrame - raceStart, line: line)
            // Straight to the video to check the finishes, unless the next race has already started.
            if timer.phase == .stopped, timer.current?.id == race.id, review == nil, !showHistory {
                review = ReviewTarget(id: race.id)
            }
        }
        // The camera was kept on behind the stopwatch only for this recording.
        if mode != .video { camera.stopPreview() }
    }

    private func controlLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.title3.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: mode == .video ? 46 : 56)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var splitList: some View {
        let splits = timer.current?.splits ?? []
        let names = timer.current?.ledgerNames ?? []
        return List {
            ForEach(Array(splits.enumerated()).reversed(), id: \.offset) { index, time in
                SplitRow(place: index + 1, time: time, previous: index > 0 ? splits[index - 1] : nil,
                         name: index < names.count ? names[index] : "")
            }
            .onDelete { offsets in
                // Rows are shown newest-first, so map back to positions in the array.
                timer.deleteSplits(at: IndexSet(offsets.map { splits.count - 1 - $0 }))
            }
        }
        .listStyle(.plain)
    }

    // MARK: Video mode

    private func cameraPanel(insets: EdgeInsets = EdgeInsets()) -> some View {
        ZStack {
            Color.black
            switch camera.status {
            case .ready:
                CameraPreview(session: camera.session, orientation: camera.orientation)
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
        .overlay(alignment: .topLeading) { cameraBadge.padding(insets) }
        .overlay(alignment: .center) {
            // Until the line has been moved once, say that it can be.
            if camera.status == .ready, timer.phase != .running, finishLine == FinishLine() {
                badge("Drag the two pink circles onto your finish line", color: .black.opacity(0.6))
            }
        }
        .overlay(alignment: .topTrailing) { lastFinish.padding(insets) }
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
        case .idle: label = "START"; color = .systemGreen
        case .running: label = "TAP"; color = .systemOrange
        case .stopped: label = padLocked ? "STOPPED" : "START"; color = padLocked ? .systemGray : .systemGreen
        }
        return TapPad(color: color) { timestamp in
            handleTap(timestamp)
        }
        .overlay(
            VStack(spacing: 4) {
                Text(label).font(.system(size: 64, weight: .black))
                if timer.phase == .stopped, !padLocked {
                    Text("next race").font(.title3.weight(.bold))
                }
            }
            .foregroundColor(.black.opacity(0.7))
            .allowsHitTesting(false)
        )
    }
}

extension ContentView {
    fileprivate func handleTap(_ timestamp: TimeInterval) {
        if timer.phase == .stopped {
            // One touch files the stopped race in History and starts the next.
            guard !padLocked else { return }
            resetRace()
        }
        let starting = timer.phase == .idle
        timer.tap(eventUptime: timestamp)
        guard starting else { return }
        let tags = tagStart()
        if mode == .video, camera.status == .ready, let race = timer.current {
            camera.startRecording(raceID: race.id, metadata: tags)
        }
    }

    // MARK: Labs: GPS and exact-time tags

    fileprivate var tagging: Bool { labsOn && labsTagging }

    fileprivate func updateTagging() {
        link.wantsPeerGPS = tagging
        if tagging {
            location.start()
            clockSync.start()
        } else {
            location.stop()
            clockSync.stop()
        }
    }

    /// Notes when and where the race started, and returns the tags for its video.
    fileprivate func tagStart() -> [AVMetadataItem] {
        guard tagging, let race = timer.current else { return [] }
        let utc = timer.startTime + clockSync.offset
        let here = location.last
        timer.setStartInfo(raceID: race.id, utc: utc, source: clockSync.source,
                           latitude: here?.coordinate.latitude, longitude: here?.coordinate.longitude,
                           accuracy: here?.horizontalAccuracy, altitude: here?.altitude)
        return RaceExport.videoMetadata(location: here, created: Clock.continuous() + clockSync.offset, details: [
            "app": "Dock Timer", "raceID": race.id.uuidString,
            "startTime": RaceExport.iso(utc), "clockSource": clockSync.source,
        ])
    }

    /// Video mode's pad: the same raw-touch surface, but see-through glass over the camera.
    fileprivate var glassPad: some View {
        let label: String
        let tint: Color
        switch timer.phase {
        case .idle: label = "START"; tint = .green
        case .running: label = "TAP"; tint = .orange
        case .stopped: label = padLocked ? "STOPPED" : "START"; tint = padLocked ? .gray : .green
        }
        return TapPad(color: .clear) { timestamp in
            handleTap(timestamp)
        }
        .liquidBackground(tint: tint, cornerRadius: 32)
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(
            VStack(spacing: 2) {
                Text(label).font(.system(size: 56, weight: .black))
                if timer.phase == .stopped, !padLocked {
                    Text("next race").font(.title3.weight(.bold))
                }
            }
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
    var name = ""

    var body: some View {
        HStack {
            Text("\(place)")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .frame(minWidth: 44, alignment: .leading)
            Text(formatTime(time))
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .layoutPriority(1)
            if !name.isEmpty {
                Text(name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer()
            if let previous {
                // Gap to the boat ahead, computed from the displayed hundredths so the numbers add up.
                let gap = centiseconds(time) - centiseconds(previous)
                Text(String(format: "+%d.%02d", gap / 100, gap % 100))
                    .font(.system(size: 22, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundColor(.secondary)
            }
        }
    }
}

private struct HeaderHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
