import Foundation
import HealthKit
import Observation

// "Workouts on the chart": the reading part. Display only, read only.
//
// Workouts of the last 72 hours (the Home chart's whole history) are READ from Apple Health with the read
// access the user already gave to "Share sleep and workouts", reduced to a small array and handed to the
// main thread. Nothing here writes to Health, uploads anything or is on the loop's path.
//
// Rules this file keeps:
// - It never asks for Health permission. If the Health sheet for workouts was never answered, nothing is
//   read and nothing is shown.
// - Nothing runs before the launch guard says the launch finished, and nothing runs in safe mode.
// - A read runs only while the app is active and the device is unlocked, in a low-priority task, at most
//   once per `minimumInterval` unless asked for by a Health sync or a switch.
// - The main thread only ever receives the finished array.
// - Heart rate (the red line in each band) is read only for the workouts in that array, once per workout,
//   at most 60 means each, and only if the Health sheet for heart rate was answered before.

/// What a workout read needs from Health. Injected so tests need no HealthKit.
protocol WorkoutMarkerReading {
    /// True once the Health sheet that covers workouts has been shown and answered. Asks nothing of the user.
    func workoutAccessWasRequested() async -> Bool
    func workouts(from: Date, to: Date) async throws -> [HealthShareWorkout]
    /// True once the Health sheet that covers heart rate ("Heart rate and activity") has been shown and
    /// answered. Asks nothing of the user.
    func heartRateAccessWasRequested() async -> Bool
    /// Mean heart rate per stretch of `seconds` between two times.
    func heartRate(from: Date, to: Date, every seconds: Int) async throws -> [WorkoutMarkers.HeartPoint]
}

extension HealthKitShareReader: WorkoutMarkerReading {}

/// The workouts the Home chart draws. Main thread only; the chart reads `items` and redraws when it changes.
@MainActor @Observable final class WorkoutMarkerStore {
    static let shared = WorkoutMarkerStore()

    private(set) var items: [WorkoutMarkers.Item] = []
    /// The heart-rate line of each workout that has one, by workout id. At most 60 points each.
    private(set) var heart: [UUID: WorkoutMarkers.HeartTrace] = [:]

    init() {
        #if DEBUG && targetEnvironment(simulator)
            // Screenshot aid: `-BaysylWorkoutSample 1` shows a made-up 58-minute paddle and 12-minute run.
            if BaysylDebug.arguments.contains("-BaysylWorkoutSample"), BaysylAddOns.workoutMarkers {
                items = BaysylDebug.sampleWorkouts()
                heart = BaysylDebug.sampleHeartTraces(for: items)
            }
        #endif
    }

    func set(_ new: [WorkoutMarkers.Item]) {
        // An equal array is not a change: the chart is not redrawn for it.
        if new != items { items = new }
    }

    func setHeart(_ new: [UUID: WorkoutMarkers.HeartTrace]) {
        if new != heart { heart = new }
    }
}

actor WorkoutMarkerService {
    enum Outcome: Equatable {
        /// The switch is off, or safe mode.
        case off
        case launching
        case throttled
        case notReady
        /// Health was never asked for workouts.
        case noAccess
        case failed
        case loaded(Int)
    }

    /// The Home chart's whole history.
    static let window: TimeInterval = 72 * 60 * 60
    static let minimumInterval: TimeInterval = 5 * 60

    static let shared = WorkoutMarkerService(
        reader: HealthKitShareReader(),
        isOn: { BaysylAddOns.workoutMarkers },
        isLaunchFinished: { BaysylLaunchGuard.shared.isFinished },
        isAppReady: { await HealthShareService.appIsActiveAndUnlocked() },
        publish: { items in await WorkoutMarkerStore.shared.set(items) },
        publishHeart: { heart in await WorkoutMarkerStore.shared.setHeart(heart) }
    )

    /// A heart-rate line read sooner than this after the workout ended may still be missing what the watch
    /// has not delivered yet: it is shown, and read again on the next read. After that it is read once.
    static let heartSettle: TimeInterval = 30 * 60

    private let reader: WorkoutMarkerReading
    private let isOn: @Sendable() -> Bool
    private let isLaunchFinished: @Sendable() -> Bool
    private let isAppReady: @Sendable() async -> Bool
    private let publish: @Sendable([WorkoutMarkers.Item]) async -> Void
    private let publishHeart: @Sendable([UUID: WorkoutMarkers.HeartTrace]) async -> Void
    private let defaults: UserDefaults
    private var lastAttempt: Date?
    /// Heart-rate lines already read, by workout id (an empty one: read, nothing there). Each workout is
    /// asked for once; only workouts in the current list are kept.
    private var heartCache: [UUID: WorkoutMarkers.HeartTrace] = [:]

    init(
        reader: WorkoutMarkerReading,
        isOn: @escaping @Sendable() -> Bool,
        isLaunchFinished: @escaping @Sendable() -> Bool,
        isAppReady: @escaping @Sendable() async -> Bool = { true },
        publish: @escaping @Sendable([WorkoutMarkers.Item]) async -> Void,
        publishHeart: @escaping @Sendable([UUID: WorkoutMarkers.HeartTrace]) async -> Void = { _ in },
        defaults: UserDefaults = .standard
    ) {
        self.reader = reader
        self.isOn = isOn
        self.isLaunchFinished = isLaunchFinished
        self.isAppReady = isAppReady
        self.publish = publish
        self.publishHeart = publishHeart
        self.defaults = defaults
    }

    private func clear() async {
        heartCache = [:]
        await publish([])
        await publishHeart([:])
    }

    /// Fire-and-forget entry point: the app became active, the launch finished, a Health sync ran, a new
    /// glucose reading arrived on Home, or a switch was turned on. Returns at once, never blocks the caller.
    nonisolated static func poke(force: Bool = false) {
        guard !BaysylLaunchGuard.isRunningTests, BaysylLaunchGuard.shared.isFinished else { return }
        // Display only: "Sleep on chart" is read at the same moments, in its own task, with its own
        // switch and the same 5-minute pace. Does nothing with its switch or Health sharing off.
        SleepMarkerService.poke(force: force)
        #if DEBUG && targetEnvironment(simulator)
            // The made-up sample stays on screen.
            if BaysylDebug.arguments.contains("-BaysylWorkoutSample") { return }
        #endif
        Task.detached(priority: .utility) {
            _ = await WorkoutMarkerService.shared.refresh(force: force)
        }
    }

    /// Reads the last 72 hours of workouts and hands the result to the chart. Never asks for permission.
    @discardableResult func refresh(now: Date = Date(), force: Bool = false) async -> Outcome {
        guard isLaunchFinished() else { return .launching }
        guard isOn() else {
            await clear()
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
        guard await reader.workoutAccessWasRequested() else {
            await clear()
            return .noAccess
        }
        let read: [HealthShareWorkout]
        do {
            read = try await reader.workouts(from: now.addingTimeInterval(-Self.window), to: now)
        } catch {
            // What is on the chart stays; the next read replaces it.
            return .failed
        }
        // The switch may have been turned off while Health was being read.
        guard isOn() else {
            await clear()
            return .off
        }
        let items = WorkoutMarkers.items(from: read, now: now)
        await publish(items)
        await refreshHeart(items, now: now)
        return .loaded(items.count)
    }

    /// The heart-rate side of a read, after the workouts are on the chart. Same guards as the read it is part
    /// of (launch finished, switch on, app active and unlocked, throttled); every failure is simply no line.
    private func refreshHeart(_ items: [WorkoutMarkers.Item], now: Date) async {
        // "Auto" maximum heart rate: the highest heart rate of the workouts of the last 90 days, worked out
        // at most once a day. Uses the workout access already checked; never read while a number is typed in.
        if HeartZoneSettings.autoIsDue(defaults: defaults, now: now),
           let past = try? await reader.workouts(from: now.addingTimeInterval(-HeartZones.autoWindow), to: now)
        {
            HeartZoneSettings.storeAuto(
                HeartZones.autoMaximum(workoutMaximums: past.compactMap(\.maximumHeartRate)),
                defaults: defaults,
                now: now
            )
        }

        let ids = Set(items.map(\.id))
        heartCache = heartCache.filter { ids.contains($0.key) }
        // Heart rate has its own Health sheet ("Heart rate and activity"). Never asked for from here: if it
        // was never answered there is no line, and the chip keeps what the workout itself carries.
        guard await reader.heartRateAccessWasRequested() else {
            heartCache = [:]
            await publishHeart([:])
            return
        }
        var shown = heartCache
        for item in items where heartCache[item.id] == nil {
            guard isOn() else {
                await clear()
                return
            }
            let seconds = WorkoutMarkers.traceBucketSeconds(duration: item.duration)
            guard let points = try? await reader.heartRate(from: item.start, to: item.end, every: seconds) else {
                continue
            }
            let trace = WorkoutMarkers.heartTrace(samples: points, start: item.start, end: item.end)
            shown[item.id] = trace
            if now.timeIntervalSince(item.end) >= Self.heartSettle { heartCache[item.id] = trace }
        }
        await publishHeart(shown.filter { !$0.value.isEmpty })
    }
}
