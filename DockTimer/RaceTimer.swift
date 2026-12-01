import Foundation

/// One timed race: when it started and every finish tap, in seconds from the start.
struct Race: Identifiable, Codable, Equatable {
    var id = UUID()
    var startedAt: Date
    var splits: [Double]
}

enum Clock {
    /// Same timebase as UITouch.timestamp (pauses while the phone sleeps).
    static func uptime() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
    }

    /// Keeps counting while the phone sleeps, and ignores wall-clock changes.
    static func continuous() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
    }

    /// Converts the hardware timestamp of a touch into the continuous timebase,
    /// so the time recorded is when the finger landed, not when the app got round to handling it.
    static func continuousTime(forEventUptime t: TimeInterval) -> Double {
        continuous() - (uptime() - t)
    }
}

func formatCentiseconds(_ cs: Int) -> String {
    String(format: "%d:%02d.%02d", cs / 6000, (cs / 100) % 60, cs % 100)
}

func centiseconds(_ t: Double) -> Int {
    Int((max(0, t) * 100).rounded(.down))
}

func formatTime(_ t: Double) -> String {
    formatCentiseconds(centiseconds(t))
}

final class RaceTimer: ObservableObject {
    enum Phase { case idle, running, stopped }

    /// Taps this soon after the start are treated as part of the start (e.g. two fingers landing together).
    static let startGuard = 1.0

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var current: Race?
    @Published private(set) var history: [Race] = []

    private var startTime = 0.0
    private var stoppedElapsed = 0.0

    init() {
        history = Store.load()
    }

    /// Handles a touch-down or key press. `eventUptime` is the hardware event timestamp.
    func tap(eventUptime: TimeInterval) {
        let t = Clock.continuousTime(forEventUptime: eventUptime)
        switch phase {
        case .idle:
            startTime = t
            current = Race(startedAt: Date(), splits: [])
            phase = .running
        case .running:
            let split = t - startTime
            guard split >= Self.startGuard else { return }
            current?.splits.append(split)
            save()
        case .stopped:
            break
        }
    }

    func stop() {
        guard phase == .running else { return }
        stoppedElapsed = Clock.continuous() - startTime
        phase = .stopped
        save()
    }

    /// Files the current race into history (if it has any splits) and gets ready for the next start.
    func reset() {
        if let race = current, !race.splits.isEmpty {
            history.insert(race, at: 0)
        }
        current = nil
        phase = .idle
        save()
    }

    func elapsed() -> Double {
        switch phase {
        case .idle: return 0
        case .running: return Clock.continuous() - startTime
        case .stopped: return stoppedElapsed
        }
    }

    func deleteSplits(at indexes: IndexSet) {
        guard var race = current else { return }
        for i in indexes.sorted(by: >) where race.splits.indices.contains(i) {
            race.splits.remove(at: i)
        }
        current = race
        save()
    }

    func deleteRaces(ids: [UUID]) {
        history.removeAll { ids.contains($0.id) }
        save()
    }

    /// Saved after every split, so a crash or a dead battery mid-race loses nothing.
    private func save() {
        var all = history
        if let race = current, !race.splits.isEmpty {
            all.insert(race, at: 0)
        }
        Store.save(all)
    }
}

enum Store {
    private static let queue = DispatchQueue(label: "DockTimer.store")

    private static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("races.json")
    }

    static func load() -> [Race] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Race].self, from: data)) ?? []
    }

    static func save(_ races: [Race]) {
        guard let data = try? JSONEncoder().encode(races) else { return }
        let target = url
        queue.async {
            try? data.write(to: target, options: .atomic)
        }
    }
}
