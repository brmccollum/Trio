import AVKit
import CoreLocation
import SwiftUI
import UIKit

/// Passes small messages between two phones through ntfy.sh (a free relay; no account).
/// Only a random link code and timestamps are sent.
final class Relay {
    private let topic: String
    private var socket: URLSessionWebSocketTask?
    private var closed = false
    var onMessage: (([String: Any]) -> Void)?
    var onConnected: ((Bool) -> Void)?

    init(code: String) {
        topic = "docktimer-link-\(code.lowercased())"
    }

    func connect() {
        closed = false
        guard let url = URL(string: "wss://ntfy.sh/\(topic)/ws") else { return }
        let socket = URLSession.shared.webSocketTask(with: url)
        self.socket = socket
        socket.resume()
        listen(socket)
    }

    func close() {
        closed = true
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func listen(_ socket: URLSessionWebSocketTask) {
        socket.receive { [weak self] result in
            guard let self, !self.closed else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message, let event = Self.json(text) {
                    switch event["event"] as? String {
                    case "open":
                        self.onConnected?(true)
                    case "message":
                        if let body = event["message"] as? String, let payload = Self.json(body) {
                            self.onMessage?(payload)
                        }
                    default:
                        break
                    }
                }
                self.listen(socket)
            case .failure:
                self.onConnected?(false)
                // Mobile signal comes and goes on a dock; keep trying.
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, !self.closed else { return }
                    self.connect()
                }
            }
        }
    }

    func send(_ payload: [String: Any]) {
        guard let url = URL(string: "https://ntfy.sh/\(topic)"),
              let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 10
        URLSession.shared.dataTask(with: request).resume()
    }

    private static func json(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// Links a starter phone at the start line to the timing phone at the finish.
///
/// The starter phone does not say "go now"; it says "the start was at this exact shared time".
/// Both phones set a shared clock from an internet time server, so however long the message takes,
/// the finish phone back-dates its race start to the moment the starter's finger hit the glass.
@MainActor
final class StartLink: ObservableObject {
    enum Role: String {
        case finish, starter
    }

    @Published private(set) var role: Role?
    @Published private(set) var code = ""
    @Published private(set) var connected = false
    /// This phone's clock error (seconds), once synced.
    @Published private(set) var uncertainty: Double?
    /// The other phone's clock error, from its last hello.
    @Published private(set) var peerUncertainty: Double?
    @Published private(set) var peerSeen: Date?
    @Published private(set) var lastStartSent: Date?
    @Published private(set) var lastStartReceived: Date?
    /// Labs: where the other phone is, from its last message (when it shares GPS).
    @Published private(set) var peerLocation: CLLocation?
    /// Labs: set on the finish phone when GPS tagging is on, so the starter shares its position.
    var wantsPeerGPS = false
    /// This phone's position, if it has one to share.
    var myLocation: (() -> CLLocation?)?
    /// The starter phone sets this when the finish phone asks for GPS.
    @Published private(set) var peerWantsGPS = false

    /// Called on the finish phone with the start moment on this phone's continuous clock.
    /// Start on this phone's continuous clock, and the starter's race number (older starters send none).
    var onRemoteStart: ((Double, Int?) -> Void)?
    /// A false start; the race number it is for, if known.
    var onRemoteCancel: ((Int?) -> Void)?

    // Starter side: races sent, and the finishes coming back from the finish phone.
    struct SentRace: Identifiable, Equatable {
        let number: Int
        let startedAt: TimeInterval   // touch uptime
        var finishes: [Double] = []
        var done = false
        var cancelled = false
        var id: Int { number }
    }
    @Published private(set) var sentRaces: [SentRace] = []
    private var nextRaceNumber = 1

    private var offset: Double?
    private var relay: Relay?
    private var loop: Task<Void, Never>?
    private var handledStarts = Set<String>()
    private let me = UUID().uuidString

    var isSynced: Bool { offset != nil }

    var peerLinked: Bool {
        guard let peerSeen else { return false }
        return Date().timeIntervalSince(peerSeen) < 75
    }

    /// Combined error of the two clocks, when both are known.
    var linkUncertainty: Double? {
        guard let uncertainty, let peerUncertainty else { return nil }
        return uncertainty + peerUncertainty
    }

    static func newCode() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<6).map { _ in letters.randomElement()! })
    }

    func begin(_ role: Role, code: String) {
        end()
        self.role = role
        self.code = code.uppercased().filter { !$0.isWhitespace }
        let relay = Relay(code: self.code)
        relay.onMessage = { [weak self] payload in
            Task { @MainActor in self?.handle(payload) }
        }
        relay.onConnected = { [weak self] up in
            Task { @MainActor in
                self?.connected = up
                if up { self?.sayHello() }
            }
        }
        relay.connect()
        self.relay = relay
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync()
                self?.sayHello()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    func end() {
        loop?.cancel()
        loop = nil
        relay?.close()
        relay = nil
        role = nil
        connected = false
        peerSeen = nil
        peerUncertainty = nil
    }

    private func sync() async {
        guard let result = await TimeSync.measure() else { return }
        // Keep the better of the old and new measurements while the old one is fresh enough.
        if let uncertainty, uncertainty < result.uncertainty * 0.7, offset != nil {
            self.uncertainty = min(uncertainty * 1.05, result.uncertainty)
            return
        }
        offset = result.offset
        uncertainty = result.uncertainty
    }

    private func sayHello() {
        guard let role else { return }
        var payload: [String: Any] = ["from": me, "type": "hello", "role": role.rawValue]
        if let uncertainty { payload["err"] = uncertainty }
        if wantsPeerGPS { payload["wantGPS"] = true }
        addLocation(to: &payload)
        relay?.send(payload)
    }

    // MARK: Starter

    /// Sends the exact shared time of a touch. Sent twice, since a dock is not the best place for signal.
    /// Returns the race number sent, or nil if the clock isn't set yet.
    @discardableResult
    func sendStart(touchUptime: TimeInterval) -> Int? {
        guard role == .starter, let offset else { return nil }
        let shared = Clock.continuousTime(forEventUptime: touchUptime) + offset
        let number = nextRaceNumber
        nextRaceNumber += 1
        var payload: [String: Any] = ["from": me, "type": "start", "id": UUID().uuidString,
                                      "t": shared, "err": uncertainty ?? 0, "race": number]
        addLocation(to: &payload)
        relay?.send(payload)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.relay?.send(payload) }
        lastStartSent = Date()
        sentRaces.insert(SentRace(number: number, startedAt: touchUptime), at: 0)
        return number
    }

    /// A false start for one race (or the latest, when no number is given).
    func sendCancel(race: Int? = nil) {
        let number = race ?? sentRaces.first?.number
        var payload: [String: Any] = ["from": me, "type": "cancel", "id": UUID().uuidString]
        if let number { payload["race"] = number }
        relay?.send(payload)
        if let i = sentRaces.firstIndex(where: { $0.number == number }) { sentRaces[i].cancelled = true }
        lastStartSent = nil
    }

    // MARK: Finish side: results back to the starter

    /// One finish, the moment it is tapped.
    func sendFinish(race: Int, place: Int, time: Double) {
        guard role == .finish else { return }
        relay?.send(["from": me, "type": "finish", "race": race, "place": place, "time": time])
    }

    /// All of a race's finishes, when it is over (and after any edits).
    func sendResults(race: Int, times: [Double]) {
        guard role == .finish else { return }
        relay?.send(["from": me, "type": "results", "race": race, "times": times])
    }

    // MARK: GPS (Labs)

    private func addLocation(to payload: inout [String: Any]) {
        guard let here = myLocation?(), here.horizontalAccuracy >= 0 else { return }
        payload["lat"] = here.coordinate.latitude
        payload["lon"] = here.coordinate.longitude
        payload["acc"] = here.horizontalAccuracy
    }

    private func readLocation(_ payload: [String: Any]) {
        guard let lat = payload["lat"] as? Double, let lon = payload["lon"] as? Double else { return }
        peerLocation = CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), altitude: 0,
                                  horizontalAccuracy: payload["acc"] as? Double ?? 10, verticalAccuracy: -1,
                                  timestamp: Date())
    }

    // MARK: Messages

    private func handle(_ payload: [String: Any]) {
        guard let from = payload["from"] as? String, from != me else { return }
        switch payload["type"] as? String {
        case "hello":
            let wasLinked = peerLinked
            peerSeen = Date()
            peerUncertainty = payload["err"] as? Double
            peerWantsGPS = payload["wantGPS"] as? Bool ?? false
            readLocation(payload)
            // Answer a new arrival straight away so both sides show "linked".
            if !wasLinked { sayHello() }
        case "start":
            peerSeen = Date()
            guard role == .finish, let id = payload["id"] as? String, !handledStarts.contains(id),
                  let shared = payload["t"] as? Double, let offset else { return }
            handledStarts.insert(id)
            peerUncertainty = payload["err"] as? Double ?? peerUncertainty
            readLocation(payload)
            let start = shared - offset
            // Ignore stale starts (a message held up for minutes belongs to another race).
            guard Clock.continuous() - start < 600 else { return }
            lastStartReceived = Date()
            onRemoteStart?(start, payload["race"] as? Int)
        case "cancel":
            guard role == .finish, let id = payload["id"] as? String, !handledStarts.contains(id) else { return }
            handledStarts.insert(id)
            onRemoteCancel?(payload["race"] as? Int)
        case "finish":
            peerSeen = Date()
            guard role == .starter, let race = payload["race"] as? Int, let place = payload["place"] as? Int,
                  let time = payload["time"] as? Double,
                  let i = sentRaces.firstIndex(where: { $0.number == race }) else { return }
            var finishes = sentRaces[i].finishes
            if place - 1 < finishes.count { finishes[place - 1] = time } else { finishes.append(time) }
            sentRaces[i].finishes = finishes.sorted()
        case "results":
            peerSeen = Date()
            guard role == .starter, let race = payload["race"] as? Int, let times = payload["times"] as? [Double],
                  let i = sentRaces.firstIndex(where: { $0.number == race }) else { return }
            sentRaces[i].finishes = times
            sentRaces[i].done = true
        default:
            break
        }
    }
}

// MARK: - Screens

/// Choose this phone's job and pair the two phones with a six-letter code.
struct LinkSheet: View {
    @ObservedObject var link: StartLink
    @Environment(\.dismiss) private var dismiss
    @AppStorage("linkCode") private var savedCode = ""
    @State private var joinCode = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("A second phone at the start line starts this phone's clock. It sends the exact moment its START was tapped, so signal delays don't matter. Both phones need mobile data or Wi-Fi.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                }

                if link.role == .finish {
                    Section("This phone is at the finish") {
                        Text(link.code)
                            .font(.system(size: 44, weight: .black, design: .monospaced))
                            .frame(maxWidth: .infinity)
                        Text("On the starter phone: Link > This phone is the starter > enter this code.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        LinkStatus(link: link)
                        Button("Unlink", role: .destructive) { link.end() }
                    }
                } else {
                    Section("This phone is at the finish") {
                        Button {
                            if savedCode.isEmpty { savedCode = StartLink.newCode() }
                            link.begin(.finish, code: savedCode)
                        } label: {
                            Label("Show a link code", systemImage: "flag.checkered")
                        }
                        if !savedCode.isEmpty {
                            Button("Make a new code") {
                                savedCode = StartLink.newCode()
                                link.begin(.finish, code: savedCode)
                            }
                            .font(.footnote)
                        }
                    }
                    Section("This phone is the starter") {
                        TextField("Code from the finish phone", text: $joinCode)
                            .font(.system(.title2, design: .monospaced))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button {
                            link.begin(.starter, code: joinCode)
                            dismiss()
                        } label: {
                            Label("Be the starter", systemImage: "figure.wave")
                        }
                        .disabled(joinCode.filter { !$0.isWhitespace }.count != 6)
                    }
                }
            }
            .navigationTitle("Link a starter phone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// One line saying whether the other phone is there and how good the clocks are.
struct LinkStatus: View {
    @ObservedObject var link: StartLink

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 9, height: 9)
                Text(text)
                    .font(.footnote.weight(.semibold))
            }
        }
    }

    private var color: Color {
        if link.peerLinked && link.isSynced { return .green }
        return link.connected ? .orange : .red
    }

    private var text: String {
        let other = link.role == .starter ? "Finish phone" : "Starter phone"
        if !link.connected { return "Connecting…" }
        if !link.isSynced { return "Setting the clock…" }
        guard link.peerLinked else { return "Waiting for the \(other.lowercased())… code \(link.code)" }
        if let error = link.linkUncertainty {
            return "\(other) linked · clocks within ±\(Int((error * 1000).rounded())) ms"
        }
        return "\(other) linked"
    }
}

/// The whole screen of the phone at the start line: one big START that is always ready for the next
/// race, and the races sent so far with their finishes coming back live from the finish phone.
struct StarterView: View {
    @ObservedObject var link: StartLink
    @StateObject private var location = LocationTracker()
    @StateObject private var camera = StartCam()
    @AppStorage("starterFilm") private var film = true
    @State private var sendFailed = false
    @State private var lastTap: TimeInterval = 0
    /// Start-line clips by race number.
    @State private var clips: [Int: StartCam.Clip] = [:]
    @State private var savingClips = Set<Int>()
    @State private var watching: StartCam.Clip?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("STARTER · \(link.code)")
                        .font(.headline)
                    LinkStatus(link: link)
                }
                Spacer()
                Button("Leave") { link.end() }
                    .font(.headline)
            }
            .padding(.horizontal)

            Text(link.isSynced ? "Tap START the instant a race goes. It's ready again for the next race straight away."
                               : "Setting the clock… wait for green.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.horizontal)
            if sendFailed {
                Text("Not sent: the clock isn't set yet.").foregroundColor(.red)
            }
            ZStack {
                if film {
                    Color.black
                    if camera.status == .ready { CameraPreview(session: camera.session) }
                }
                TapPad(color: film ? .clear : (link.isSynced ? .systemGreen : .systemGray)) { timestamp in
                    // Two taps in a row would start two races; ignore a second tap within 3 s.
                    guard timestamp - lastTap > 3 else { return }
                    lastTap = timestamp
                    guard let race = link.sendStart(touchUptime: timestamp) else {
                        sendFailed = true
                        return
                    }
                    sendFailed = false
                    if film, camera.status == .ready {
                        savingClips.insert(race)
                        camera.markStart(race: race, touchUptime: timestamp) { clip in
                            savingClips.remove(race)
                            if let clip { clips[race] = clip }
                        }
                    }
                }
                .modifier(StarterPadStyle(film: film, synced: link.isSynced))
                .overlay(
                    VStack(spacing: 4) {
                        Text("START")
                            .font(.system(size: 64, weight: .black))
                        Text("race \((link.sentRaces.first?.number ?? 0) + 1)")
                            .font(.title2.weight(.bold))
                    }
                    .foregroundColor(film ? .white : .black.opacity(0.7))
                    .shadow(color: film ? .black.opacity(0.6) : .clear, radius: 4)
                    .allowsHitTesting(false)
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .frame(height: film ? 320 : 240)
            .padding(.horizontal)
            Toggle("Film each start (2 s before to 5 s after)", isOn: $film)
                .font(.footnote)
                .padding(.horizontal)

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(link.sentRaces) { race in
                        SentRaceCard(race: race, clipSaving: savingClips.contains(race.number),
                                     hasClip: clips[race.number] != nil,
                                     watch: { watching = clips[race.number] },
                                     falseStart: { link.sendCancel(race: race.number) })
                    }
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            link.myLocation = { [weak location] in location?.last }
            if link.peerWantsGPS { location.start() }
            if film { camera.start() }
        }
        .onDisappear { camera.stop() }
        .onChange(of: film) { on in if on { camera.start() } else { camera.stop() } }
        .sheet(isPresented: Binding(get: { watching != nil }, set: { if !$0 { watching = nil } })) {
            if let watching { StartClipView(clip: watching) }
        }
        // The finish phone has Labs GPS tagging on: share this phone's position so the course can be measured.
        .onChange(of: link.peerWantsGPS) { wants in
            if wants { location.start() } else { location.stop() }
        }
    }
}

/// One race the starter has sent: its clock, and the finishes as they come in.
struct SentRaceCard: View {
    let race: StartLink.SentRace
    var clipSaving = false
    var hasClip = false
    var watch: () -> Void = {}
    let falseStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Race \(race.number)").font(.headline)
                Spacer()
                if race.cancelled {
                    Text("false start, cancelled").font(.subheadline).foregroundColor(.red)
                } else if race.done {
                    Text("finished").font(.subheadline).foregroundColor(.green)
                } else {
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Text(formatTime(Clock.uptime() - race.startedAt))
                            .font(.headline.monospacedDigit())
                    }
                }
            }
            if race.finishes.isEmpty {
                Text(race.cancelled ? "" : "No finishes yet").font(.subheadline).foregroundColor(.secondary)
            } else {
                Text(race.finishes.enumerated().map { "\($0.offset + 1). \(formatTime($0.element))" }
                        .joined(separator: "   "))
                    .font(.subheadline.monospacedDigit())
            }
            if clipSaving {
                Label("Saving start video…", systemImage: "video").font(.footnote).foregroundColor(.secondary)
            } else if hasClip {
                Button(action: watch) {
                    Label("Start video", systemImage: "play.rectangle.fill")
                }
                .buttonStyle(.borderedProminent)
            }
            if !race.cancelled, !race.done, race.finishes.isEmpty, Clock.uptime() - race.startedAt < 120 {
                Button(role: .destructive, action: falseStart) {
                    Text("False start: cancel race \(race.number)")
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(Color.gray.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// The starter's pad: solid green, or see-through glass over the start-line camera.
private struct StarterPadStyle: ViewModifier {
    let film: Bool
    let synced: Bool

    func body(content: Content) -> some View {
        if film {
            content.liquidBackground(tint: synced ? .green : .gray, cornerRadius: 24)
        } else {
            content
        }
    }
}

/// One start-line clip: play it, jump to the START, step frame by frame, share it.
struct StartClipView: View {
    let clip: StartCam.Clip
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                VideoPlayer(player: player)
                    .frame(maxHeight: .infinity)
                Text(String(format: "START was tapped %.2f s into this clip.", clip.startAt))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                HStack(spacing: 8) {
                    Button("−1 frame") { step(-1) }
                    Button("Show START") { seek(clip.startAt) }
                        .buttonStyle(.borderedProminent)
                    Button("+1 frame") { step(1) }
                }
                .buttonStyle(.bordered)
                HStack(spacing: 8) {
                    Button("Play ¼ speed") {
                        seek(max(0, clip.startAt - 1))
                        player.rate = 0.25
                    }
                    Button("Play") {
                        seek(0)
                        player.play()
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .navigationTitle("Race \(clip.race) start")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { ShareLink(item: clip.url) }
            }
        }
        .onAppear {
            player.replaceCurrentItem(with: AVPlayerItem(url: clip.url))
            seek(clip.startAt)
        }
        .onDisappear { player.pause() }
    }

    private func seek(_ seconds: Double) {
        player.pause()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }
}
