import Foundation
import Observation

// "Sleep on chart": the reading part. Display only, read only.
//
// Sleep samples of the Home chart's history are READ from Apple Health with the read access the user already
// gave to "Share sleep and workouts", collapsed into one period per night or nap and handed to the main
// thread. Nothing here writes to Health, uploads anything or is on the loop's path.
//
// Rules this file keeps (the same as `WorkoutMarkerService`, plus the sharing switch):
// - It never asks for Health permission. If the Health sheet for sleep was never answered, nothing is read
//   and nothing is shown.
// - Nothing runs before the launch guard says the launch finished, and nothing runs in safe mode, with
//   "Sleep on chart" off or with "Share sleep and workouts" off.
// - A read runs only while the app is active and the device is unlocked, in a low-priority task, at most
//   once per `minimumInterval` unless forced. It is only ever started by `WorkoutMarkerService.poke` (so
//   never more often than the workout read) or by its own switch.
// - The main thread only ever receives the finished array.

/// What a sleep read needs from Health. Injected so tests need no HealthKit.
protocol SleepMarkerReading {
    /// True once the Health sheet that covers sleep has been shown and answered. Asks nothing of the user.
    func sleepAccessWasRequested() async -> Bool
    func sleepSamples(from: Date, to: Date) async throws -> [HealthShareSleepSample]
}

extension HealthKitShareReader: SleepMarkerReading {}

/// The sleep periods the Home chart draws. Main thread only; the chart reads `items` and redraws when it
/// changes.
@MainActor @Observable final class SleepMarkerStore {
    static let shared = SleepMarkerStore()

    private(set) var items: [SleepMarkers.Item] = []

    init() {
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylSleepSample 1` shows a made-up night and a made-up nap. Never real data.
            if BaysylDebug.arguments.contains("-BaysylSleepSample"), BaysylAddOns.sleepMarkers {
                items = SleepMarkerStore.sample(now: Date())
            }
        #endif
    }

    func set(_ new: [SleepMarkers.Item]) {
        // An equal array is not a change: the chart is not redrawn for it.
        if new != items { items = new }
    }

    #if DEBUG && targetEnvironment(simulator)
        /// A night of 6 h 40 min that ended 9 hours ago and a 50-minute nap that ended 2 hours ago.
        static func sample(now: Date) -> [SleepMarkers.Item] {
            let nightEnd = now.addingTimeInterval(-9 * 3600)
            let napEnd = now.addingTimeInterval(-2 * 3600)
            return [
                SleepMarkers.Item(start: nightEnd.addingTimeInterval(-7 * 3600), end: nightEnd, minutes: 400, kind: .sleep),
                SleepMarkers.Item(start: napEnd.addingTimeInterval(-50 * 60), end: napEnd, minutes: 50, kind: .nap)
            ]
        }
    #endif
}

actor SleepMarkerService {
    enum Outcome: Equatable {
        /// "Sleep on chart" is off, "Share sleep and workouts" is off, or safe mode.
        case off
        case launching
        case throttled
        case notReady
        /// Health was never asked for sleep.
        case noAccess
        case failed
        case loaded(Int)
    }

    /// The Home chart's whole history, as for workouts.
    static let window: TimeInterval = WorkoutMarkerService.window
    /// Samples are read from this much before the window, so a night that straddles the window's start is
    /// collapsed whole (its label is then that of the whole night, not of the part inside the window).
    static let lookBehind: TimeInterval = 12 * 60 * 60
    /// The same pace as the workout read.
    static let minimumInterval: TimeInterval = WorkoutMarkerService.minimumInterval

    static let shared = SleepMarkerService(
        reader: HealthKitShareReader(),
        isOn: {
            // Safe mode is inside both; the second is the stored "Share sleep and workouts" switch.
            BaysylAddOns.sleepMarkers && BaysylAddOns.healthShare
                && UserDefaults.standard.bool(forKey: HealthShareDefaultsStore.enabledKey)
        },
        isLaunchFinished: { BaysylLaunchGuard.shared.isFinished },
        isAppReady: { await HealthShareService.appIsActiveAndUnlocked() },
        publish: { items in await SleepMarkerStore.shared.set(items) }
    )

    private let reader: SleepMarkerReading
    private let isOn: @Sendable() -> Bool
    private let isLaunchFinished: @Sendable() -> Bool
    private let isAppReady: @Sendable() async -> Bool
    private let publish: @Sendable([SleepMarkers.Item]) async -> Void
    private var lastAttempt: Date?

    init(
        reader: SleepMarkerReading,
        isOn: @escaping @Sendable() -> Bool,
        isLaunchFinished: @escaping @Sendable() -> Bool,
        isAppReady: @escaping @Sendable() async -> Bool = { true },
        publish: @escaping @Sendable([SleepMarkers.Item]) async -> Void
    ) {
        self.reader = reader
        self.isOn = isOn
        self.isLaunchFinished = isLaunchFinished
        self.isAppReady = isAppReady
        self.publish = publish
    }

    /// Fire-and-forget entry point. Called by `WorkoutMarkerService.poke` (same moments, same pace) and by
    /// the "Sleep on chart" switch. Returns at once, never blocks the caller.
    nonisolated static func poke(force: Bool = false) {
        guard !BaysylLaunchGuard.isRunningTests, BaysylLaunchGuard.shared.isFinished else { return }
        #if DEBUG && targetEnvironment(simulator)
            // The made-up sample stays on screen.
            if BaysylDebug.arguments.contains("-BaysylSleepSample") { return }
        #endif
        Task.detached(priority: .utility) {
            _ = await SleepMarkerService.shared.refresh(force: force)
        }
    }

    /// Reads the sleep samples of the chart's history and hands the periods to the chart. Never asks for
    /// permission.
    ///
    /// A night still in progress is shown only as far as Health has samples for it: the period ends at its
    /// last sample (never after `now`), and grows with later reads.
    @discardableResult func refresh(now: Date = Date(), force: Bool = false) async -> Outcome {
        guard isLaunchFinished() else { return .launching }
        guard isOn() else {
            await publish([])
            return .off
        }
        if !force, let last = lastAttempt {
            let elapsed = now.timeIntervalSince(last)
            // A clock that went backwards must not block reads for good.
            if elapsed >= 0, elapsed < Self.minimumInterval { return .throttled }
        }
        // Health is unreadable while the device is locked, and a read has no business in the background.
        guard await isAppReady() else { return .notReady }
        lastAttempt = now
        guard await reader.sleepAccessWasRequested() else {
            await publish([])
            return .noAccess
        }
        let windowStart = now.addingTimeInterval(-Self.window)
        let samples: [HealthShareSleepSample]
        do {
            samples = try await reader.sleepSamples(from: windowStart.addingTimeInterval(-Self.lookBehind), to: now)
        } catch {
            // What is on the chart stays; the next read replaces it.
            return .failed
        }
        // A switch may have been turned off while Health was being read.
        guard isOn() else {
            await publish([])
            return .off
        }
        let periods = HealthShareCollapser.sleepPeriods(from: samples)
        let items = SleepMarkers.items(from: periods, now: now).filter { $0.end > windowStart }
        await publish(items)
        return .loaded(items.count)
    }
}
