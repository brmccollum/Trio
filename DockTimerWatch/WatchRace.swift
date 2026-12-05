import Foundation
import WatchConnectivity
import WatchKit

/// The watch as a tap pad for the phone: START, a tap per boat, STOP.
/// Every touch is stamped on the watch the moment it lands and sent to the phone as a clock time,
/// so a message that arrives late still gives the right time. The phone keeps the race.
@MainActor
final class WatchRace: NSObject, ObservableObject {
    enum Phase: String { case idle, running, stopped }

    @Published private(set) var phase: Phase = .idle
    /// The start, on this watch's clock.
    @Published private(set) var start = Date()
    @Published private(set) var finishes = 0
    @Published private(set) var lastSplit: Double?
    /// Every finish time so far, fastest first, and the names the phone has for them.
    @Published private(set) var splits: [Double] = []
    @Published private(set) var names: [String] = []
    @Published private(set) var stoppedAt: Double = 0
    @Published private(set) var phoneReachable = false

    /// Taps this soon after the start count as part of the start (same as the phone).
    private static let startGuard = 1.0
    /// Phone clock minus watch clock, in seconds, measured by timing messages there and back.
    private var offset = 0.0
    private var bestTrip = Double.infinity

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// A touch on the pad.
    func tap() {
        let now = Date()
        switch phase {
        case .idle, .stopped:
            start = now
            finishes = 0
            lastSplit = nil
            splits = []
            names = []
            phase = .running
            WKInterfaceDevice.current().play(.start)
            send("start", at: now)
        case .running:
            let split = now.timeIntervalSince(start)
            guard split >= Self.startGuard else { return }
            finishes += 1
            lastSplit = split
            splits.append(split)
            splits.sort()
            WKInterfaceDevice.current().play(.click)
            send("tap", at: now)
        }
    }

    func stop() {
        guard phase == .running else { return }
        let now = Date()
        stoppedAt = now.timeIntervalSince(start)
        phase = .stopped
        WKInterfaceDevice.current().play(.stop)
        send("stop", at: now)
    }

    func elapsed(at date: Date) -> Double {
        switch phase {
        case .idle: return 0
        case .running: return max(0, date.timeIntervalSince(start))
        case .stopped: return stoppedAt
        }
    }

    private func send(_ kind: String, at date: Date) {
        let event: [String: Any] = ["event": kind, "at": date.timeIntervalSince1970 + offset, "id": UUID().uuidString]
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        if session.isReachable {
            // If the quick way fails, the slow guaranteed way still gets it there with the same time.
            session.sendMessage(event, replyHandler: nil) { _ in session.transferUserInfo(event) }
        } else {
            session.transferUserInfo(event)
        }
    }

    /// Times a message to the phone and back a few times; the quickest trip gives the best clock offset.
    private func measureOffset(rounds: Int = 5) {
        let session = WCSession.default
        guard rounds > 0, session.activationState == .activated, session.isReachable else { return }
        let sent = Date().timeIntervalSince1970
        session.sendMessage(["ping": sent], replyHandler: { reply in
            let back = Date().timeIntervalSince1970
            guard let phone = reply["wall"] as? Double else { return }
            Task { @MainActor in
                let trip = back - sent
                if trip < self.bestTrip {
                    self.bestTrip = trip
                    self.offset = phone - (sent + back) / 2
                }
                self.measureOffset(rounds: rounds - 1)
            }
        }, errorHandler: { _ in })
    }

    /// The phone's race as it stands (it may have been started or stopped there).
    private func apply(_ state: [String: Any]) {
        guard let raw = state["phase"] as? String, let phonePhase = Phase(rawValue: raw) else { return }
        let count = state["count"] as? Int ?? 0
        let phoneSplits = state["splits"] as? [Double] ?? []
        let phoneNames = state["names"] as? [String] ?? []
        switch phonePhase {
        case .running:
            guard let phoneStart = state["start"] as? Double else { return }
            start = Date(timeIntervalSince1970: phoneStart - offset)
            // A tap of ours may still be on its way to the phone.
            finishes = phase == .running ? max(finishes, count) : count
            if phase != .running {
                lastSplit = nil
                splits = []
            }
            // The phone's list is the real one once it has caught up with our taps.
            if phoneSplits.count >= splits.count {
                splits = phoneSplits
                names = phoneNames
            }
            phase = .running
        case .stopped:
            if phase == .running { stoppedAt = Date().timeIntervalSince(start) }
            finishes = count
            if phoneSplits.count >= splits.count {
                splits = phoneSplits
                names = phoneNames
            }
            phase = .stopped
        case .idle:
            // Only a race this watch isn't in the middle of.
            if phase == .stopped { phase = .idle }
        }
    }
}

extension WatchRace: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        let reachable = session.isReachable
        let state = session.receivedApplicationContext
        Task { @MainActor in
            self.phoneReachable = reachable
            self.measureOffset()
            if self.phase == .idle { self.apply(state) }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.phoneReachable = reachable
            if reachable {
                self.bestTrip = .infinity
                self.measureOffset()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(applicationContext) }
    }
}
