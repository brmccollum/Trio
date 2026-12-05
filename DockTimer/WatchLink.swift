import Foundation
import WatchConnectivity

/// The phone's end of the Apple Watch tap pad. The watch sends START, each finish and STOP as clock
/// times; they are handed on in order, and kept until the main screen is there to take them.
@MainActor
final class WatchLink: NSObject, ObservableObject {
    static let shared = WatchLink()

    enum Event {
        /// Times are on the phone's continuous clock.
        case start(Double), finish(Double), stop
    }

    /// Set by the main screen. Events that arrived before it was set are delivered straight away.
    var handler: ((Event) -> Void)? {
        didSet { deliver() }
    }
    private var waiting: [Event] = []
    private var seen: Set<String> = []

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Tells the watch where the race stands, so a race started or stopped on the phone shows there too.
    func push(phase: String, startWall: Double?, splits: [Double], names: [String]) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        var state: [String: Any] = ["phase": phase, "count": splits.count, "splits": splits, "names": names]
        if let startWall { state["start"] = startWall }
        try? WCSession.default.updateApplicationContext(state)
    }

    private func take(_ message: [String: Any]) {
        guard let kind = message["event"] as? String, let at = message["at"] as? Double,
              let id = message["id"] as? String, seen.insert(id).inserted else { return }
        // From a clock time to this phone's continuous clock.
        let time = Clock.continuous() - (Date().timeIntervalSince1970 - at)
        switch kind {
        case "start": waiting.append(.start(time))
        case "tap": waiting.append(.finish(time))
        case "stop": waiting.append(.stop)
        default: return
        }
        deliver()
    }

    private func deliver() {
        guard let handler, !waiting.isEmpty else { return }
        let events = waiting
        waiting = []
        events.forEach(handler)
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.take(message) }
    }

    /// The watch timing a message there and back, to line its clock up with this phone's.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        replyHandler(["wall": Date().timeIntervalSince1970])
        Task { @MainActor in self.take(message) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor in self.take(userInfo) }
    }
}
