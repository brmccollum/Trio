import Combine
import ConnectIQ
import CoreData
import Foundation
import LoopKit
import Swinject

// MARK: - GarminManager Protocol

/// Manages Garmin devices, allowing the app to select devices, update a known device list,
/// and send watch-state data to connected Garmin watch apps.
protocol GarminManager {
    /// Prompts the user to select Garmin devices, returning the chosen devices in a publisher.
    /// - Returns: A publisher that eventually outputs an array of selected `IQDevice` objects.
    func selectDevices() -> AnyPublisher<[IQDevice], Never>

    /// Updates the currently tracked device list. This typically persists the device list and
    /// triggers re-registration for any relevant ConnectIQ events.
    /// - Parameter devices: The new array of `IQDevice` objects to track.
    func updateDeviceList(_ devices: [IQDevice])

    /// Takes raw JSON-encoded watch-state data and dispatches it to any connected watch apps.
    /// - Parameter data: The JSON-encoded data representing the watch state.
    func sendWatchStateData(_ data: Data)

    /// The devices currently known to the app. May be loaded from disk or user selection.
    var devices: [IQDevice] { get }
}

// MARK: - BaseGarminManager

/// Concrete implementation of `GarminManager` that handles:
///  - Device registration/unregistration with Garmin ConnectIQ
///  - Data persistence for selected devices
///  - Generating & sending watch-state updates (glucose, IOB, COB, etc.) to Garmin watch apps.
final class BaseGarminManager: NSObject, GarminManager, Injectable {
    // MARK: - Dependencies & Properties

    /// Observes system-wide notifications, including `.openFromGarminConnect`.
    @Injected() private var notificationCenter: NotificationCenter!

    /// Broadcaster used for publishing or subscribing to global events (e.g., unit changes).
    @Injected() private var broadcaster: Broadcaster!

    /// APSManager containing insulin pump logic, e.g., for making bolus requests, reading basal info, etc.
    @Injected() private var apsManager: APSManager!

    /// Manages local user settings, such as glucose units (mg/dL or mmol/L).
    @Injected() private var settingsManager: SettingsManager!

    /// Stores, retrieves, and updates glucose data in CoreData.
    @Injected() private var glucoseStorage: GlucoseStorage!

    /// Stores, retrieves, and updates insulin dose determinations in CoreData.
    @Injected() private var determinationStorage: DeterminationStorage!

    /// JSON settings store, used here to read the glucose target profile.
    @Injected() private var fileStorage: FileStorage!

    @Injected() private var iobService: IOBService!
    @Injected() private var trioAlertManager: TrioAlertManager!

    /// Persists the user's device list between app launches.
    @Persisted(key: "BaseGarminManager.persistedDevices") private var persistedDevices: [GarminDevice] = []

    /// Router for presenting alerts or navigation flows (injected via Swinject).
    private let router: Router

    /// Garmin ConnectIQ shared instance for watch interactions.
    private let connectIQ = ConnectIQ.sharedInstance()

    /// Keeps references to watch apps (both watchface & data field) for each registered device.
    private var watchApps: [IQApp] = []

    /// The "Baysyl dose" watch app on each registered device (Garmin test bolus, 0.1 U proof of concept).
    /// Empty unless the switch is on. Kept apart from `watchApps` on purpose: this app is never sent
    /// watch-state data, only answers to its own hello and dose01 messages.
    private var doseApps: [IQApp] = []

    /// A set of Combine cancellables for managing the lifecycle of various subscriptions.
    private var cancellables = Set<AnyCancellable>()

    /// Holds a promise used when the user is selecting devices (via `showDeviceSelection()`).
    private var deviceSelectionPromise: Future<[IQDevice], Never>.Promise?

    /// Subject for debouncing watch state updates
    private let watchStateSubject = PassthroughSubject<Data, Never>()

    /// Current glucose units, either mg/dL or mmol/L, read from user settings.
    private var units: GlucoseUnits = .mgdL

    /// Glucose color scheme, read from user settings and forwarded to watch apps
    /// that can color glucose themselves.
    private var glucoseColorScheme: GlucoseColorScheme = .staticColor

    // MARK: - Debug Logging

    /// Enable/disable watch state preparation and throttling logs:
    /// - Glucose/IOB received, waiting for determination
    /// - Determination arrived, cancelled timer
    /// - Preparing/Prepared watch state, Skipping - data unchanged
    /// - Settings throttle timer started/running/fired
    private let debugWatchState = true

    /// Enable/disable watch status and communication logs:
    /// - Device status changes (connected, notConnected, etc.)
    /// - Registered watchface/datafield
    /// - Sending to / Successfully sent
    /// - Watchface/datafield config changed
    private let debugGarminEnabled = true

    /// Helper method for conditional watch status/comms logging.
    /// Logs messages only if debugGarminEnabled is true.
    /// - Parameter message: The debug message to log.
    private func debugGarmin(_ message: String) {
        guard debugGarminEnabled else { return }
        debug(.watchManager, message)
    }

    // MARK: - Device Ready State (SDK 1.8+)

    /// Tracks which devices have completed characteristic discovery and are ready for communication.
    /// In SDK 1.8+, `deviceStatusChanged: connected` does NOT mean the device is ready.
    /// We must wait for `deviceCharacteristicsDiscovered:` before sending messages.
    private var readyDevices: Set<UUID> = []

    // MARK: - Deduplication

    /// Hash of last sent data to prevent duplicate broadcasts
    private var lastSentDataHash: Int?

    /// Hash of last prepared data to skip redundant preparation
    private var lastPreparedDataHash: Int?
    private var lastPreparedWatchState: [GarminWatchState]?

    // MARK: - Glucose/Determination Coordination

    /// Delay before sending glucose if determination hasn't arrived (seconds)
    /// Based on log analysis: avg delay ~5s, max ~11s with new timer coordination
    private let glucoseFallbackDelay: TimeInterval = 10

    /// Pending glucose fallback task - cancelled if determination arrives first
    private var pendingGlucoseFallback: DispatchWorkItem?

    /// Queue for glucose fallback timer
    private let timerQueue = DispatchQueue(label: "BaseGarminManager.timerQueue", qos: .utility)

    // MARK: - Settings Change Throttle

    /// Track previous Garmin settings to detect what specifically changed
    private var previousGarminSettings = GarminWatchSettings()

    /// Pending settings update task - waits for user to finish making changes
    private var pendingSettingsUpdate: DispatchWorkItem?

    /// Latest settings data to send when throttle timer fires
    private var pendingSettingsData: Data?

    /// How long to wait for additional settings changes before sending (seconds)
    private let settingsThrottleDuration: TimeInterval = 10

    // MARK: - CoreData & Subscriptions

    /// Queue for handling Core Data change notifications
    private let queue = DispatchQueue(label: "BaseGarminManager.queue", qos: .utility)

    /// Publishes any changed CoreData objects that match our filters (e.g., OrefDetermination, GlucoseStored).
    private var coreDataPublisher: AnyPublisher<Set<NSManagedObjectID>, Never>?

    /// Additional local subscriptions (separate from `cancellables`) for CoreData events.
    private var subscriptions = Set<AnyCancellable>()

    /// Represents the main (view) context for CoreData, typically used on the main thread.
    let viewContext = CoreDataStack.shared.persistentContainer.viewContext

    /// Array of Garmin `IQDevice` objects currently tracked.
    /// Changing this property triggers re-registration and updates persisted devices.
    private(set) var devices: [IQDevice] = [] {
        didSet {
            // Persist newly updated device list
            persistedDevices = devices.map(GarminDevice.init)
            // Re-register for events, app messages, etc.
            registerDevices(devices)
        }
    }

    // MARK: - Initialization

    /// Creates a new `BaseGarminManager`, injecting required services, restoring any persisted devices,
    /// and setting up watchers for data changes (e.g., glucose updates).
    /// - Parameter resolver: Swinject resolver for injecting dependencies like the Router.
    init(resolver: Resolver) {
        router = resolver.resolve(Router.self)!
        super.init()
        injectServices(resolver)

        connectIQ?.initialize(withUrlScheme: "Trio", uiOverrideDelegate: self)

        restoreDevices()

        subscribeToOpenFromGarminConnect()
        subscribeToWatchState()
        subscribeToDoseSwitch()

        units = settingsManager.settings.units
        glucoseColorScheme = settingsManager.settings.glucoseColorScheme
        previousGarminSettings = settingsManager.settings.garminSettings

        broadcaster.register(SettingsObserver.self, observer: self)
        // Glucose targets are not part of TrioSettings, so editing the target profile
        // notifies this observer rather than firing settingsDidChange.
        broadcaster.register(BGTargetsObserver.self, observer: self)

        coreDataPublisher =
            CoreDataStack.shared.entityChangePublisher
                .receive(on: queue)
                .share()
                .eraseToAnyPublisher()

        // Glucose updates - start 20s fallback timer
        // When loop is working: determination arrives within ~5s, cancels timer, sends complete data
        // When loop is slow/failing: timer fires after 20s, sends glucose with stale loop data
        // This ensures watch gets fresh glucose even if loop doesn't complete
        glucoseStorage.updatePublisher
            .receive(on: DispatchQueue.global(qos: .background))
            .sink { [weak self] _ in
                self?.handleGlucoseUpdate()
            }
            .store(in: &subscriptions)

        // IOB updates - also wait for determination like glucose does
        iobService.iobPublisher
            .receive(on: DispatchQueue.global(qos: .background))
            .sink { [weak self] _ in
                self?.handleIOBUpdate()
            }
            .store(in: &subscriptions)

        registerHandlers()
    }

    // MARK: - Settings Helpers

    /// Returns the currently configured Garmin watchface from settings
    private var currentWatchface: GarminWatchface {
        settingsManager.settings.garminSettings.watchface
    }

    /// Returns the currently configured Garmin datafield from settings
    private var currentDatafield: GarminDatafield {
        settingsManager.settings.garminSettings.datafield
    }

    /// Returns whether watchface data transmission is enabled in settings
    private var isWatchfaceDataEnabled: Bool {
        settingsManager.settings.garminSettings.isWatchfaceDataEnabled
    }

    /// SwissAlpine watchface and the complication app use historical glucose data (24 entries).
    /// Trio watchface only uses current reading.
    ///
    /// The complication app needs it for the 2 h graph in its own view; the complications
    /// it publishes read only element 0 and work without history.
    private var needsHistoricalGlucoseData: Bool {
        currentWatchface == .swissalpine
            || currentWatchface == .complication
    }

    /// Returns the display name for an app UUID (watchface or datafield).
    /// Use this for routine log messages where UUID adds noise.
    private func appDisplayName(for uuid: UUID) -> String {
        if uuid == currentWatchface.watchfaceUUID {
            return "watchface:\(currentWatchface.displayName)"
        } else if uuid == currentDatafield.datafieldUUID {
            return "datafield:\(currentDatafield.displayName)"
        } else if uuid == GarminDose.appUUID {
            return GarminDose.appName
        } else {
            return "unknown app"
        }
    }

    /// Returns the detailed display name including UUID for an app.
    /// Use this for registration/connection messages and error scenarios where UUID identification is valuable.
    /// This helps with debugging when multiple versions/distributions exist (local, test, live builds).
    private func appDetailedName(for uuid: UUID) -> String {
        if uuid == currentWatchface.watchfaceUUID {
            return "watchface:\(currentWatchface.displayName) (\(uuid.uuidString))"
        } else if uuid == currentDatafield.datafieldUUID {
            return "datafield:\(currentDatafield.displayName) (\(uuid.uuidString))"
        } else {
            return "unknown app (\(uuid.uuidString))"
        }
    }

    // MARK: - Internal Setup / Handlers

    /// Sets up handlers for OrefDetermination and GlucoseStored entity changes in CoreData.
    /// When these change, we re-compute the Garmin watch state and send updates to the watch.
    private func registerHandlers() {
        // OrefDetermination changes - debounce at CoreData level
        coreDataPublisher?
            .filteredByEntityName("OrefDetermination")
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.triggerWatchStateUpdate(triggeredBy: "Determination")
            }
            .store(in: &subscriptions)

        // GlucoseStored changes - catches single glucose inserts that updatePublisher misses
        // (updatePublisher only fires for batch inserts, not single glucose readings)
        // Debounce at subscriber level to collapse multiple rapid CoreData notifications into one
        coreDataPublisher?
            .filteredByEntityName("GlucoseStored")
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleGlucoseUpdate()
            }
            .store(in: &subscriptions)
    }

    /// Handles glucose updates with delayed fallback
    /// Waits up to 10 seconds for determination to arrive before sending glucose-only update
    /// This ensures we send complete data when loop is working, but still update watch if loop is slow/failing
    private func handleGlucoseUpdate() {
        guard !devices.isEmpty else { return }

        // Cancel any existing fallback timer
        pendingGlucoseFallback?.cancel()

        // Create new fallback task
        let fallback = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            Task {
                do {
                    if self.debugWatchState {
                        debug(
                            .watchManager,
                            "Garmin: Glucose fallback timer fired (no determination in \(Int(self.glucoseFallbackDelay))s)"
                        )
                    }

                    let watchState = try await self.setupGarminWatchState(triggeredBy: "Glucose")
                    let watchStateData = try JSONEncoder().encode(watchState)
                    self.watchStateSubject.send(watchStateData)
                } catch {
                    debug(.watchManager, "Garmin: Error in glucose fallback: \(error)")
                }
            }
        }

        pendingGlucoseFallback = fallback
        timerQueue.asyncAfter(deadline: .now() + glucoseFallbackDelay, execute: fallback)

        if debugWatchState {
            debug(.watchManager, "Garmin: Glucose received - waiting \(Int(glucoseFallbackDelay))s for determination")
        }
    }

    /// Handles IOB updates with delayed fallback
    /// Also waits up to 10 seconds for determination to arrive, restarting the shared timer
    /// This prevents IOB changes from triggering premature watch updates before determination arrives
    private func handleIOBUpdate() {
        guard !devices.isEmpty else { return }

        // Cancel any existing fallback timer (restart the 20s window)
        pendingGlucoseFallback?.cancel()

        // Create new fallback task
        let fallback = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            Task {
                do {
                    if self.debugWatchState {
                        debug(
                            .watchManager,
                            "Garmin: IOB fallback timer fired (no determination in \(Int(self.glucoseFallbackDelay))s)"
                        )
                    }

                    let watchState = try await self.setupGarminWatchState(triggeredBy: "IOB")
                    let watchStateData = try JSONEncoder().encode(watchState)
                    self.watchStateSubject.send(watchStateData)
                } catch {
                    debug(.watchManager, "Garmin: Error in IOB fallback: \(error)")
                }
            }
        }

        pendingGlucoseFallback = fallback
        timerQueue.asyncAfter(deadline: .now() + glucoseFallbackDelay, execute: fallback)

        if debugWatchState {
            debug(.watchManager, "Garmin: IOB received - waiting \(Int(glucoseFallbackDelay))s for determination")
        }
    }

    /// Triggers watch state preparation and sends to debounce subject
    /// If triggered by Determination, cancels pending glucose fallback timer
    private func triggerWatchStateUpdate(triggeredBy trigger: String) {
        guard !devices.isEmpty else { return }

        // If determination arrived, cancel the glucose fallback timer
        // Determination includes both fresh glucose and loop data
        if trigger == "Determination" {
            if pendingGlucoseFallback != nil {
                pendingGlucoseFallback?.cancel()
                pendingGlucoseFallback = nil
                if debugWatchState {
                    debug(.watchManager, "Garmin: Determination arrived - cancelled glucose fallback timer")
                }
            }
        }

        Task {
            do {
                let watchState = try await setupGarminWatchState(triggeredBy: trigger)
                let watchStateData = try JSONEncoder().encode(watchState)
                watchStateSubject.send(watchStateData)
            } catch {
                debug(.watchManager, "Garmin: Error preparing watch state (\(trigger)): \(error)")
            }
        }
    }

    /// Sends settings update with throttle - waits for user to finish making changes
    /// If timer already running, just updates data without rescheduling
    /// When timer fires, sends the latest collected data
    private func sendSettingsUpdateThrottled() {
        guard !devices.isEmpty else { return }

        // If timer already scheduled, just log and return - data will be fresh when timer fires
        if pendingSettingsUpdate != nil {
            if debugWatchState {
                debug(.watchManager, "Garmin: Settings throttle timer running, waiting for more changes")
            }
            return
        }

        // Create new throttled task
        let throttledTask = DispatchWorkItem { [weak self] in
            guard let self = self else { return }

            if self.debugWatchState {
                debug(.watchManager, "Garmin: Settings throttle timer fired - sending update")
            }

            Task {
                do {
                    let watchState = try await self.setupGarminWatchState(triggeredBy: "Settings")
                    let watchStateData = try JSONEncoder().encode(watchState)
                    self.watchStateSubject.send(watchStateData)
                } catch {
                    debug(.watchManager, "Garmin: Error preparing settings watch state: \(error)")
                }
            }

            // Clean up
            self.pendingSettingsUpdate = nil
            self.pendingSettingsData = nil
        }

        pendingSettingsUpdate = throttledTask
        timerQueue.asyncAfter(deadline: .now() + settingsThrottleDuration, execute: throttledTask)

        if debugWatchState {
            debug(.watchManager, "Garmin: Settings throttle timer started (\(Int(settingsThrottleDuration))s)")
        }
    }

    // MARK: - CoreData Fetch Methods

    /// Fetches recent glucose readings from CoreData, up to specified limit.
    /// - Parameter limit: Maximum number of glucose entries to fetch (default: 2)
    /// - Returns: An array of `NSManagedObjectID`s for glucose readings.
    private func fetchGlucose(limit: Int = 2) async throws -> [NSManagedObjectID] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "fetchGlucose"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.glucose,
            key: "date",
            ascending: false,
            fetchLimit: limit
        )

        return try await context.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return fetchedResults.map(\.objectID)
        }
    }

    /// Fetches the most recent temporary basal rate from CoreData pump history.
    /// - Returns: An array containing the NSManagedObjectID of the latest temp basal event, if any.
    private func fetchTempBasals() async throws -> [NSManagedObjectID] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "fetchTempBasals"
        // a scheduled-basal row is a rate assertion, not a running temp basal: with fetchLimit 1
        // it would otherwise become "the current temp basal" on the watch
        let tempBasalPredicate = NSPredicate(format: "tempBasal != nil AND tempBasal.isScheduledBasal == NO")
        let compoundPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate.pumpHistoryLast24h,
            tempBasalPredicate
        ])

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: PumpEventStored.self,
            onContext: context,
            predicate: compoundPredicate,
            key: "timestamp",
            ascending: false,
            fetchLimit: 1,
            relationshipKeyPathsForPrefetching: ["tempBasal"]
        )

        return try await context.perform {
            guard let pumpEvents = results as? [PumpEventStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return pumpEvents.map(\.objectID)
        }
    }

    /// Fetches all determinations from the last 30 minutes (no fetch limit).
    /// Returns them sorted newest first, allowing us to find both enacted and suggested determinations.
    /// - Returns: An array of `NSManagedObjectID`s for all determinations in the 30-minute window.
    private func fetchDeterminations30Min() async throws -> [NSManagedObjectID] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "fetchDeterminations30Min"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: OrefDetermination.self,
            onContext: context,
            predicate: NSPredicate.predicateFor30MinAgoForDetermination,
            key: "deliverAt",
            ascending: false,
            fetchLimit: 0 // No limit - get all determinations in 30min window
        )

        return try await context.perform {
            guard let fetchedResults = results as? [OrefDetermination] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }
            return fetchedResults.map(\.objectID)
        }
    }

    // MARK: - Watch State Setup

    /// Builds an array of GarminWatchState objects containing current glucose, trend, loop data, and historical readings.
    /// Historical data is included for watchfaces that support it (e.g., SwissAlpine).
    /// - Parameter triggeredBy: A string describing what triggered this update (for debugging/logging).
    /// - Returns: An array of `GarminWatchState` objects with the latest watch data.
    func setupGarminWatchState(triggeredBy: String = #function) async throws -> [GarminWatchState] {
        // Skip if no devices connected
        guard !devices.isEmpty else {
            return []
        }

        if debugWatchState {
            debug(.watchManager, "Garmin: Preparing watch state [Trigger: \(triggeredBy)]")
        }

        // Fetch glucose - SwissAlpine needs 24, Trio needs 2 (for delta calculation)
        let glucoseLimit = needsHistoricalGlucoseData ? 24 : 2
        let glucoseIds = try await fetchGlucose(limit: glucoseLimit)

        // Fetch all determinations from last 30 minutes (no limit)
        // This ensures we get both enacted and suggested determinations
        let allDeterminationIds = try await fetchDeterminations30Min()

        let tempBasalIds = try await fetchTempBasals()

        // Scheduled profile target only, matching the Home chart -- overrides and temp
        // targets are not reflected.
        let bgTargets = await fileStorage.retrieveAsync(OpenAPS.Settings.bgTargets, as: BGTargets.self)
            ?? BGTargets(from: OpenAPS.defaults(for: OpenAPS.Settings.bgTargets))
            ?? BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [])
        let targetGlucoseValue = bgTargets.currentTarget().map { Int16(truncating: $0 as NSDecimalNumber) }

        // Extract all needed values from self before entering perform block (Sendable compliance)
        let unitsValue = units
        let iobValue = formatIOB(iobService.currentIOB ?? Decimal(0))
        let basalProfile = settingsManager.preferences.basalProfile as? [BasalProfileEntry] ?? []
        let displayPrimaryChoice = settingsManager.settings.garminSettings.primaryAttributeChoice.rawValue
        let displaySecondaryChoice = settingsManager.settings.garminSettings.secondaryAttributeChoice.rawValue
        // Short form, not the enum raw value: this is the wire format the watchface reads.
        let colorSchemeValue = glucoseColorScheme == .dynamicColor ? "dynamic" : "static"
        let needsHistoricalData = needsHistoricalGlucoseData
        // Off-world face only: one short Baysyl line (display only). The brief store is not read at all
        // for the other faces. This async function runs off the main thread, so the store's lock may wait.
        let selectedWatchface = currentWatchface
        let baysylNowValue: String? = selectedWatchface == .offworld
            ? selectedWatchface.baysylNow(from: BaysylBriefStore.shared.displayBrief)
            : nil
        let shouldDebug = debugWatchState
        let previousHash = lastPreparedDataHash
        let previousWatchState = lastPreparedWatchState

        // Capture context locally for use in perform block
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "setupGarminWatchState"

        let watchStates = await context.perform {
            // Fetch Core Data objects inside perform block
            let glucoseObjects = glucoseIds.compactMap { context.object(with: $0) as? GlucoseStored }
            let allDeterminationObjects = allDeterminationIds.compactMap { context.object(with: $0) as? OrefDetermination }
            let tempBasalObjects = tempBasalIds.compactMap { context.object(with: $0) as? PumpEventStored }
            var watchStates: [GarminWatchState] = []

            let unitsHint = unitsValue == .mgdL ? "mgdl" : "mmol"

            // Find enacted determination for timestamp (when loop actually ran)
            // If no enacted determination exists in last 30 min, use a synthetic timestamp
            // of "31 minutes ago" so watchface can distinguish between:
            //   - nil = no data received yet (watch startup)
            //   - 31+ min old = loop is stale
            let enactedDetermination = allDeterminationObjects.first(where: { $0.enacted })
            let enactedTimestamp: Date = enactedDetermination?.timestamp ?? Date().addingTimeInterval(-31 * 60)

            // Extract data values from most recent determination (enacted or suggested)
            // Suggested sets provide latest calculations even if loop hasn't run yet
            var cobValue: Double?
            var sensRatioValue: Double?
            var isfValue: Int16?
            var eventualBGValue: Int16?

            if let latestDetermination = allDeterminationObjects.first {
                cobValue = Double(latestDetermination.cob)

                if let ratio = latestDetermination.sensitivityRatio {
                    sensRatioValue = Double(truncating: ratio)
                }

                if let isf = latestDetermination.insulinSensitivity {
                    isfValue = Int16(truncating: isf)
                }

                if let eventualBG = latestDetermination.eventualBG {
                    eventualBGValue = Int16(truncating: eventualBG)
                }
            }

            // TBR from temp basal or profile
            var tbrValue: Double?
            if let firstTempBasal = tempBasalObjects.first,
               let tempBasalData = firstTempBasal.tempBasal,
               let tempRate = tempBasalData.rate
            {
                tbrValue = Double(truncating: tempRate)
            } else {
                // Fall back to scheduled basal from profile
                if !basalProfile.isEmpty {
                    let now = Date()
                    let calendar = Calendar.current
                    let currentTimeMinutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)

                    for entry in basalProfile.reversed() {
                        if entry.minutes <= currentTimeMinutes {
                            tbrValue = Double(entry.rate)
                            break
                        }
                    }
                }
            }

            // Process glucose readings
            let entriesToSend = needsHistoricalData ? glucoseObjects.count : 1

            for (index, glucose) in glucoseObjects.enumerated() {
                guard index < entriesToSend else { break }

                let glucoseValue = glucose.glucose

                var watchState = GarminWatchState()

                // Loop timestamp: Only use enacted determination timestamp (never glucose timestamp)
                // This shows when the loop actually executed, not when glucose was received
                if index == 0 {
                    watchState.date = UInt64(enactedTimestamp.timeIntervalSince1970 * 1000)
                } else {
                    watchState.date = glucose.date.map { UInt64($0.timeIntervalSince1970 * 1000) }
                }

                watchState.sgv = glucoseValue

                // Only add extended data for first entry
                if index == 0 {
                    watchState.direction = glucose.direction ?? "--"

                    // Delta calculation
                    if glucoseObjects.count > 1 {
                        watchState.delta = glucose.glucose - glucoseObjects[1].glucose
                    } else {
                        watchState.delta = 0
                    }

                    // Glucose timestamp: Used by watchface to determine if glucose is fresh
                    // Enables green coloring when: enacted loop is 6+ min old but glucose is <10 min old
                    watchState.glucoseDate = glucose.date.map { UInt64($0.timeIntervalSince1970 * 1000) }

                    watchState.units_hint = unitsHint
                    watchState.iob = iobValue
                    watchState.cob = cobValue
                    watchState.tbr = tbrValue
                    watchState.isf = isfValue
                    watchState.eventualBG = eventualBGValue
                    watchState.sensRatio = sensRatioValue
                    watchState.displayPrimaryAttributeChoice = displayPrimaryChoice
                    watchState.displaySecondaryAttributeChoice = displaySecondaryChoice
                    watchState.glucoseColorScheme = colorSchemeValue
                    watchState.targetGlucose = targetGlucoseValue
                    watchState.baysylNow = baysylNowValue
                }

                watchStates.append(watchState)
            }

            // Deduplicate: Check if data is unchanged from last preparation
            let currentHash = watchStates.hashValue
            if currentHash == previousHash {
                if shouldDebug {
                    debug(.watchManager, "Garmin: Skipping - data unchanged")
                }
                return previousWatchState ?? watchStates
            }

            if shouldDebug {
                let iobFormatted = String(format: "%.1f", watchStates.first?.iob ?? 0)
                let cobFormatted = String(format: "%.0f", watchStates.first?.cob ?? 0)
                let tbrFormatted = String(format: "%.2f", watchStates.first?.tbr ?? 0)
                let sensRatioFormatted = String(format: "%.2f", watchStates.first?.sensRatio ?? 0)
                let targetFormatted = watchStates.first?.targetGlucose.map { "\($0)" } ?? "none"
                debug(
                    .watchManager,
                    "Garmin: Prepared \(watchStates.count) entries - sgv: \(watchStates.first?.sgv ?? 0), iob: \(iobFormatted), cob: \(cobFormatted), tbr: \(tbrFormatted), eventualBG: \(watchStates.first?.eventualBG ?? 0), sensRatio: \(sensRatioFormatted), colorScheme: \(watchStates.first?.glucoseColorScheme ?? "none"), target: \(targetFormatted)"
                )
            }

            return watchStates
        }

        // Cache for deduplication (outside perform block)
        lastPreparedDataHash = watchStates.hashValue
        lastPreparedWatchState = watchStates

        return watchStates
    }

    /// Formats IOB (Insulin On Board) value with 1 decimal precision for display.
    /// Prevents small values from rounding to zero by enforcing a minimum magnitude of 0.1.
    /// - Parameter value: The IOB value to format.
    /// - Returns: The formatted IOB value as a Double with 1 decimal place.
    private func formatIOB(_ value: Decimal) -> Double {
        let doubleValue = NSDecimalNumber(decimal: value).doubleValue
        if doubleValue.magnitude < 0.1, doubleValue != 0 {
            return doubleValue > 0 ? 0.1 : -0.1
        }
        return (doubleValue * 10).rounded() / 10
    }

    // MARK: - Device & App Registration

    /// Registers the given devices for ConnectIQ events (device status changes) and watch app messages.
    /// It also creates and registers watch apps (watchface + data field) for each device.
    /// - Parameter devices: The devices to register.
    private func registerDevices(_ devices: [IQDevice]) {
        watchApps.removeAll()

        // Reset broadcast hash so newly registered apps receive data
        // Without this, hash deduplication could skip sending to new apps if data unchanged
        lastSentDataHash = nil

        // Note: Do NOT clear readyDevices here. The device ready state is based on BLE
        // characteristic discovery, which only happens on new connections. Re-registering
        // for app messages doesn't affect the underlying BLE connection state.

        for device in devices {
            connectIQ?.register(forDeviceEvents: device, delegate: self)

            // Register watchface if enabled
            if isWatchfaceDataEnabled,
               let watchfaceUUID = currentWatchface.watchfaceUUID,
               let watchfaceApp = IQApp(uuid: watchfaceUUID, store: UUID(), device: device)
            {
                debugGarmin("Garmin: Registered \(appDetailedName(for: watchfaceUUID))")
                watchApps.append(watchfaceApp)
                connectIQ?.register(forAppMessages: watchfaceApp, delegate: self)
            } else if !isWatchfaceDataEnabled {
                debugGarmin("Garmin: Watchface data disabled - skipping watchface registration")
            }

            // Always register datafield (if configured)
            if let datafieldUUID = currentDatafield.datafieldUUID,
               let datafieldApp = IQApp(uuid: datafieldUUID, store: UUID(), device: device)
            {
                debugGarmin("Garmin: Registered \(appDetailedName(for: datafieldUUID))")
                watchApps.append(datafieldApp)
                connectIQ?.register(forAppMessages: datafieldApp, delegate: self)
            }
        }

        // Garmin test bolus: does nothing unless its switch is on (see registerDoseApps).
        registerDoseApps()
    }

    /// Restores previously persisted devices from local storage into `devices`.
    private func restoreDevices() {
        devices = persistedDevices.map(\.iqDevice)
    }

    // MARK: - Simulator Support

    #if targetEnvironment(simulator)
        /// Mock IQDevice class for simulator testing
        /// Minimal implementation just for testing - no actual Garmin functionality
        class MockIQDevice: IQDevice {
            private let _uuid: UUID
            private let _friendlyName: String
            private let _modelName: String

            override var uuid: UUID { _uuid }
            override var friendlyName: String { _friendlyName }
            override var modelName: String { _modelName }
            var status: IQDeviceStatus { .connected }

            init(uuid: UUID, friendlyName: String, modelName: String) {
                _uuid = uuid
                _friendlyName = friendlyName
                _modelName = modelName
                super.init()
            }

            @available(*, unavailable) required init?(coder _: NSCoder) {
                fatalError("init(coder:) not implemented for mock device")
            }

            /// Shared simulated device UUID for consistency across the app
            static let simulatedUUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")
                ?? UUID()

            /// Creates the standard simulated Enduro 3 device
            static func createSimulated() -> MockIQDevice {
                MockIQDevice(
                    uuid: simulatedUUID,
                    friendlyName: "Enduro 3 Sim",
                    modelName: "Enduro 3"
                )
            }
        }
    #endif

    // MARK: - Combine Subscriptions

    /// Subscribes to the `.openFromGarminConnect` notification, parsing devices from the given URL
    /// and updating the device list accordingly.
    private func subscribeToOpenFromGarminConnect() {
        notificationCenter
            .publisher(for: .openFromGarminConnect)
            .sink { [weak self] notification in
                guard let self = self, let url = notification.object as? URL else { return }
                self.parseDevices(for: url)
            }
            .store(in: &cancellables)
    }

    /// Subscribes to watch state updates with debouncing
    private func subscribeToWatchState() {
        watchStateSubject
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] data in
                self?.broadcastWatchStateData(data)
            }
            .store(in: &cancellables)
    }

    // MARK: - Parsing & Broadcasting

    /// Parses devices from a Garmin Connect URL and updates our `devices` property.
    /// - Parameter url: The URL provided by Garmin Connect containing device selection info.
    private func parseDevices(for url: URL) {
        let parsed = connectIQ?.parseDeviceSelectionResponse(from: url) as? [IQDevice]
        devices = parsed ?? []
        deviceSelectionPromise?(.success(devices))
        deviceSelectionPromise = nil
    }

    /// Broadcasts watch state data to all registered apps
    private func broadcastWatchStateData(_ data: Data) {
        // Deduplicate: Use stable content-based hash (sorted JSON bytes)
        let currentHash: Int
        if let sortedData = try? JSONSerialization.data(
            withJSONObject: JSONSerialization.jsonObject(with: data, options: []),
            options: [.sortedKeys]
        ) {
            currentHash = sortedData.base64EncodedString().hashValue
        } else {
            currentHash = data.count // Fallback
        }

        if currentHash == lastSentDataHash {
            if debugWatchState {
                debug(.watchManager, "Garmin: Skipping broadcast - data unchanged")
            }
            return
        }

        guard let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []) else {
            debug(.watchManager, "Garmin: Invalid JSON for watch-state data")
            return
        }

        watchApps.forEach { app in
            guard let appUUID = app.uuid else {
                debug(.watchManager, "Garmin: Skipping app with undefined UUID")
                return
            }
            let appName = self.appDisplayName(for: appUUID)

            // Check if device is ready (SDK 1.8+ requirement)
            guard let device = app.device, readyDevices.contains(device.uuid) else {
                debugGarmin("Garmin: Skipping \(appName) - device not ready")
                return
            }

            connectIQ?.getAppStatus(app) { [weak self] status in
                guard status?.isInstalled == true else {
                    debug(.watchManager, "Garmin: App not installed: \(appName)")
                    return
                }
                self?.debugGarmin("Garmin: Sending to \(appName)")
                self?.sendMessage(jsonObject as Any, to: app, appName: appName)
            }
        }

        // Update last sent hash after initiating send
        lastSentDataHash = currentHash
    }

    // MARK: - GarminManager Conformance

    /// Prompts the user to select one or more Garmin devices, returning a publisher that emits
    /// the final array of selected devices once the user finishes selection.
    /// - Returns: An `AnyPublisher` emitting `[IQDevice]` on success, or empty array on error/timeout.
    func selectDevices() -> AnyPublisher<[IQDevice], Never> {
        Future { [weak self] promise in
            guard let self = self else {
                promise(.success([]))
                return
            }
            self.deviceSelectionPromise = promise
            self.connectIQ?.showDeviceSelection()
        }
        .timeout(.seconds(120), scheduler: DispatchQueue.main)
        .replaceEmpty(with: [])
        .eraseToAnyPublisher()
    }

    /// Updates the manager's list of devices, typically after user selection or manual changes.
    /// - Parameter devices: The new array of `IQDevice` objects to track.
    func updateDeviceList(_ devices: [IQDevice]) {
        self.devices = devices
    }

    /// Sends the given watch state data to the debounce subject for eventual broadcast.
    /// - Parameter data: JSON-encoded data representing the latest watch state.
    func sendWatchStateData(_ data: Data) {
        watchStateSubject.send(data)
    }

    // MARK: - Helper: Sending Messages

    /// Sends a message to a given IQApp with optional progress and completion callbacks.
    /// Retries once after a short delay if the first attempt fails (SDK may need time after re-registration).
    /// - Parameters:
    ///   - msg: The data to send to the watch app.
    ///   - app: The `IQApp` instance representing the watchface or data field.
    ///   - appName: The display name of the app for logging.
    ///   - isRetry: Whether this is a retry attempt (to prevent infinite retries).
    private func sendMessage(_ msg: Any, to app: IQApp, appName: String, isRetry: Bool = false) {
        connectIQ?.sendMessage(
            msg,
            to: app,
            progress: { _, _ in },
            completion: { [weak self] result in
                switch result {
                case .success:
                    debug(.watchManager, "Garmin: Successfully sent to \(appName)")
                default:
                    if isRetry {
                        debug(.watchManager, "Garmin: FAILED to send to \(appName) (retry also failed)")
                    } else {
                        debug(.watchManager, "Garmin: FAILED to send to \(appName) - will retry in 2s")
                        // Retry after delay - SDK may need time after re-registration
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            self?.debugGarmin("Garmin: Retrying send to \(appName)")
                            self?.sendMessage(msg, to: app, appName: appName, isRetry: true)
                        }
                    }
                }
            }
        )
    }
}

// MARK: - Extensions

extension BaseGarminManager: IQUIOverrideDelegate, IQDeviceEventDelegate, IQAppMessageDelegate {
    // MARK: - IQUIOverrideDelegate

    /// Called if the Garmin Connect Mobile app is not installed or otherwise not available.
    /// Typically, you would show an alert or prompt the user to install the app from the store.
    func needsToInstallConnectMobile() {
        debug(.apsManager, "Garmin is not available")
        let content = Alert.Content(
            title: String(localized: "Garmin is not available"),
            body: String(
                localized:
                "The app Garmin Connect must be installed to use Trio.\nGo to the App Store to download it."
            ),
            acknowledgeActionButtonLabel: String(localized: "OK")
        )
        let alert = Alert(
            identifier: Alert.Identifier(
                managerIdentifier: "trio.garmin",
                alertIdentifier: "connect.mobile.missing"
            ),
            foregroundContent: content,
            backgroundContent: content,
            trigger: .immediate,
            interruptionLevel: .active,
            sound: nil
        )
        trioAlertManager?.issueAlert(alert)
    }

    // MARK: - IQDeviceEventDelegate

    /// Called whenever the status of a registered Garmin device changes (e.g., connected, not found, etc.).
    /// Note: In SDK 1.8+, `connected` does NOT mean ready for communication.
    /// Wait for `deviceCharacteristicsDiscovered:` before sending messages.
    /// - Parameters:
    ///   - device: The device whose status has changed.
    ///   - status: The new status for the device.
    func deviceStatusChanged(_ device: IQDevice, status: IQDeviceStatus) {
        // Always log connection state changes - critical for diagnosing SDK issues
        switch status {
        case .invalidDevice:
            debug(.watchManager, "Garmin: Device status -> invalidDevice")
            readyDevices.remove(device.uuid)
        case .bluetoothNotReady:
            debug(.watchManager, "Garmin: Device status -> bluetoothNotReady")
            readyDevices.remove(device.uuid)
        case .notFound:
            debug(.watchManager, "Garmin: Device status -> notFound")
            readyDevices.remove(device.uuid)
        case .notConnected:
            debug(.watchManager, "Garmin: Device status -> notConnected")
            readyDevices.remove(device.uuid)
        case .connected:
            debug(.watchManager, "Garmin: Device status -> connected (waiting for characteristics)")
        @unknown default:
            debug(.watchManager, "Garmin: Device status -> unknown(\(status.rawValue))")
        }
    }

    /// Called when device characteristics are discovered and the device is ready for communication.
    /// This is required in SDK 1.8+ - sending before this callback may fail.
    /// - Parameter device: The device whose characteristics have been discovered.
    func deviceCharacteristicsDiscovered(_ device: IQDevice) {
        debug(.watchManager, "Garmin: Device characteristics discovered - ready for communication")
        readyDevices.insert(device.uuid)

        // Trigger a data send now that device is ready
        // This ensures newly connected devices get data promptly
        triggerWatchStateUpdate(triggeredBy: "DeviceReady")
    }

    // MARK: - IQAppMessageDelegate

    /// Called when a message arrives from a Garmin watch app (watchface or data field).
    /// If the watch requests a "status" update, we call `setupGarminWatchState()` asynchronously
    /// and re-send the watch state data.
    /// - Parameters:
    ///   - message: The message content from the watch app.
    ///   - app: The watch app sending the message.
    func receivedMessage(_ message: Any, from app: IQApp) {
        guard let appUUID = app.uuid else {
            debug(.watchManager, "Garmin: Received message from app with undefined UUID - ignoring")
            return
        }
        // Garmin test bolus: messages from the "Baysyl dose" app take their own path and are NOT logged whole
        // (a dose01 message carries the proof of the code). Nothing below this line sees them.
        if let doseUUID = GarminDose.appUUID, appUUID == doseUUID {
            handleDoseMessage(message, from: app, appUUID: appUUID)
            return
        }

        let appName = appDisplayName(for: appUUID)
        debugGarmin("Garmin: Received message '\(message)' from \(appName)")

        // If watch requests status update, send current data via unified path
        guard let statusString = message as? String, statusString == "status" else {
            return
        }

        // Use triggerWatchStateUpdate for consistent deduplication and debouncing
        // This prevents double sends when watchface request coincides with determination
        triggerWatchStateUpdate(triggeredBy: "WatchRequest")
    }
}

// MARK: - Garmin test bolus (0.1 U proof of concept)

/// The thin, impure side of the Garmin test bolus. Every rule lives in `GarminDoseRules` (pure, unit-tested)
/// and `GarminDoseGate` (nonce and ledger); this extension only reads the app's state into a
/// `GarminDoseFacts`, asks for the decision, and acts on it.
///
/// On accept it calls `APSManager.enactBolus(amount:isSMB:callback:)`: the same call the Apple Watch bolus
/// request ends in (`BaseWatchManager.handleBolusRequest`), with the constant `GarminDose.amount`.
///
/// With the switch off or in safe mode nothing here reads anything: the dose app is not registered with
/// Connect IQ, and a message that arrives anyway is answered with the refusal before any fact is gathered.
extension BaseGarminManager {
    /// Re-registers the dose app when the switch is turned on or off.
    private func subscribeToDoseSwitch() {
        Foundation.NotificationCenter.default
            .publisher(for: GarminDose.switchChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.registerDoseApps()
            }
            .store(in: &cancellables)
    }

    /// Listens to the "Baysyl dose" watch app on every registered device while the switch is on (and not in
    /// safe mode); stops listening otherwise. With the switch off and nothing registered before, this makes
    /// no Connect IQ call at all. Listening accepts nothing by itself: every message goes through
    /// `GarminDoseRules`.
    private func registerDoseApps() {
        for app in doseApps {
            connectIQ?.unregister(forAppMessages: app, delegate: self)
        }
        doseApps.removeAll()

        // The stored switch first (off unless the user turned it on), then safe mode.
        let switchOn = (UserDefaults.standard.object(forKey: BaysylAddOns.garminTestBolusKey) as? Bool) ?? false
        guard switchOn, !BaysylLaunchGuard.shared.isSafeMode, let doseUUID = GarminDose.appUUID else { return }
        for device in devices {
            if let doseApp = IQApp(uuid: doseUUID, store: UUID(), device: device) {
                doseApps.append(doseApp)
                connectIQ?.register(forAppMessages: doseApp, delegate: self)
            }
        }
        debug(.watchManager, "Garmin dose: listening on \(doseApps.count) device(s)")
    }

    /// Routes one message from the "Baysyl dose" watch app. Called on the thread Connect IQ delivers on.
    private func handleDoseMessage(_ message: Any, from app: IQApp, appUUID: UUID) {
        // Pure: looks only at the message.
        let parsed = GarminDoseMessage.parse(message)

        // First of all: safe mode and the switch. Refused here, before any fact is gathered (no Core Data
        // fetch, no Keychain read, no validator).
        let switchOn = (UserDefaults.standard.object(forKey: BaysylAddOns.garminTestBolusKey) as? Bool) ?? false
        let safeMode = BaysylLaunchGuard.shared.isSafeMode
        if let refusal = GarminDoseRules.switchRefusal(switchOn: switchOn, safeMode: safeMode) {
            debug(.watchManager, "Garmin dose: message REFUSED (\(refusal.rawValue))")
            if parsed == .hello {
                sendDoseHelloAnswer(nonce: nil, refusal: refusal, to: app)
            } else {
                sendDoseReply(type: GarminDose.Wire.result, ok: false, why: refusal.why, to: app)
            }
            return
        }

        // Computed, not assumed, although the caller has already matched the id.
        let fromDoseApp = appUUID == GarminDose.appUUID
        var deviceRegistered = false
        if let device = app.device, let deviceID = device.uuid {
            deviceRegistered = devices.contains(where: { $0.uuid == deviceID })
        }

        switch parsed {
        case .hello:
            debug(.watchManager, "Garmin dose: hello received")
            Task { [weak self] in
                guard let self else { return }
                let facts = await self.gatherDoseFacts(fromDoseApp: fromDoseApp, deviceRegistered: deviceRegistered)
                let answer = GarminDoseGate.shared.hello(facts)
                if let refusal = answer.refusal {
                    debug(.watchManager, "Garmin dose: hello answered not ready (\(refusal.rawValue))")
                } else {
                    debug(.watchManager, "Garmin dose: hello answered ready, nonce issued")
                }
                self.sendDoseHelloAnswer(nonce: answer.nonce, refusal: answer.refusal, to: app)
            }

        case let .dose(nonce, proof):
            debug(.watchManager, "Garmin dose: request received")
            Task { [weak self] in
                guard let self else { return }
                let facts = await self.gatherDoseFacts(fromDoseApp: fromDoseApp, deviceRegistered: deviceRegistered)
                let decision = GarminDoseGate.shared.resolve(
                    facts,
                    nonce: nonce,
                    proof: proof,
                    code: GarminDoseCodeStore.load()
                )
                switch decision {
                case .refuse(.nonceUsed):
                    // A repeat of a message already decided (a duplicate delivery, or a replay). NO answer:
                    // an answer here could overwrite, on the watch, the result of the request that was accepted.
                    debug(.watchManager, "Garmin dose: request IGNORED (nonceUsed), no answer sent")
                case let .refuse(reason):
                    debug(.watchManager, "Garmin dose: request REFUSED (\(reason.rawValue))")
                    self.sendDoseReply(type: GarminDose.Wire.result, ok: false, why: reason.why, to: app)
                case .accept:
                    debug(.watchManager, "Garmin dose: request ACCEPTED, asking APS manager for \(GarminDose.amount) U")
                    // The Note goes into the fork's Note outbox first, so there is a record even if the app
                    // stops during delivery. It says "requested": delivery is reported by the pump history.
                    BaysylNoteOutbox.shared.enqueue(GarminDose.acceptedNote)
                    // "result ok" means REQUESTED, not delivered. The watch waits for the final below.
                    self.sendDoseReply(type: GarminDose.Wire.result, ok: true, why: GarminDose.requestedText, to: app)
                    // The same call the Apple Watch bolus request makes. The amount is the constant.
                    await self.apsManager
                        .enactBolus(amount: Double(GarminDose.amount), isSMB: false) { [weak self] success, text in
                            debug(.watchManager, "Garmin dose: APS manager reported \(success ? "success" : "FAILURE"): \(text)")
                            let why: String = success ? GarminDose.deliveredText : GarminDose.failedText(text)
                            self?.sendDoseReply(type: GarminDose.Wire.final, ok: success, why: why, to: app)
                        }
                }
            }

        case let .invalid(reason):
            debug(.watchManager, "Garmin dose: message REFUSED (\(reason.rawValue))")
            sendDoseReply(type: GarminDose.Wire.result, ok: false, why: reason.why, to: app)
        }
    }

    /// Reads the facts the decision needs. No side effects. Only ever called with the switch on and safe mode
    /// off. The ledger, the clocks and the wrong-code count are filled by the gate under its lock; the values
    /// given for them here are placeholders it overwrites.
    private func gatherDoseFacts(fromDoseApp: Bool, deviceRegistered: Bool) async -> GarminDoseFacts {
        let now = Date()
        let reading = await latestSensorGlucoseForDose()

        let pump = apsManager.pumpManager
        let pumpStatus = pump?.status.pumpStatus
        var roundedAmount: Decimal?
        if let pump {
            // What the pump would really deliver for 0.1 U, in whole thousandths so the comparison is exact.
            let rounded: Double = pump.roundToSupportedBolusVolume(units: Double(GarminDose.amount))
            if rounded.isFinite, rounded >= 0, rounded < 1000 {
                roundedAmount = Decimal(Int((rounded * 1000).rounded())) / Decimal(1000)
            }
        }

        // Insulin on board: the figure the app shows, and the one in the loop's own IOB file with its time.
        // The larger of the two is checked against max IOB; the file's time says how old the figure is.
        let fileEntry: IOBEntry? = iobService.iobProjection.first
        var iob: Decimal? = iobService.currentIOB
        if let shown = iob, let fromFile = fileEntry?.iob {
            iob = max(shown, fromFile)
        }

        // The app's own validator for boluses from outside the bolus screen (the one Shortcuts and remote
        // control use). Resolved here, not injected, so nothing of it exists while the switch is off.
        // Not found, or a throw, leaves nil (refused).
        var validatorAllowed: Bool?
        if let validator = TrioApp.resolver.resolve(BolusSafetyValidator.self) {
            do {
                let verdict: BolusSafetyResult = try await validator.validate(bolusAmount: GarminDose.amount)
                validatorAllowed = verdict == .allowed
                if verdict != .allowed {
                    debug(.watchManager, "Garmin dose: safety validator said \(verdict)")
                }
            } catch {
                debug(.watchManager, "Garmin dose: safety validator could not run: \(error)")
            }
        } else {
            debug(.watchManager, "Garmin dose: safety validator not found")
        }

        return GarminDoseFacts(
            now: now,
            switchOn: (UserDefaults.standard.object(forKey: BaysylAddOns.garminTestBolusKey) as? Bool) ?? false,
            safeMode: BaysylLaunchGuard.shared.isSafeMode,
            codeSet: GarminDoseCodeStore.isSet,
            wrongProofs: 0,
            fromDoseApp: fromDoseApp,
            deviceRegistered: deviceRegistered,
            uptime: 0,
            boot: 0,
            acceptedAt: [],
            lastLoopAt: apsManager.lastLoopDate,
            glucose: reading?.value,
            glucoseAt: reading?.date,
            glucosePerMinute: reading?.perMinute,
            iob: iob,
            iobAt: fileEntry?.time,
            validatorAllowed: validatorAllowed,
            maxIOB: settingsManager.preferences.maxIOB,
            maxBolus: settingsManager.pumpSettings.maxBolus,
            pumpPresent: pump != nil,
            pumpSuspended: pumpStatus?.suspended ?? false,
            bolusInProgress: pumpStatus?.bolusing ?? false,
            roundedAmount: roundedAmount
        )
    }

    /// The newest glucose reading, if it came from the sensor, and the change per minute since the sensor
    /// reading before it (nil when there is none, or it was typed in, or the two are too far apart). A newest
    /// reading that was typed in by hand gives nil (the request is then refused: "No glucose reading").
    private func latestSensorGlucoseForDose() async -> (value: Int, date: Date, perMinute: Double?)? {
        guard let ids = try? await fetchGlucose(limit: 2), let newest = ids.first else { return nil }
        let earlier: NSManagedObjectID? = ids.count > 1 ? ids[1] : nil
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "latestSensorGlucoseForDose"
        return await context.perform { () -> (value: Int, date: Date, perMinute: Double?)? in
            guard let object = context.object(with: newest) as? GlucoseStored,
                  !object.isManual,
                  let date = object.date
            else { return nil }
            let value = Int(object.glucose)
            var perMinute: Double?
            if let earlier,
               let before = context.object(with: earlier) as? GlucoseStored,
               !before.isManual,
               let beforeDate = before.date
            {
                perMinute = GarminDoseRules.ratePerMinute(
                    latest: value,
                    latestAt: date,
                    previous: Int(before.glucose),
                    previousAt: beforeDate
                )
            }
            return (value: value, date: date, perMinute: perMinute)
        }
    }

    /// The answer to a hello: a nonce and "Ready", or no nonce and the reason.
    private func sendDoseHelloAnswer(nonce: String?, refusal: GarminDoseRefusal?, to app: IQApp) {
        let issued: String = nonce ?? ""
        let ready: Bool = refusal == nil && !issued.isEmpty
        let why: String = refusal?.why ?? (ready ? "Ready" : GarminDoseRefusal.internalError.why)
        let reply: [String: Any] = [
            GarminDose.Wire.type: GarminDose.Wire.nonce,
            GarminDose.Wire.nonce: ready ? issued : "",
            GarminDose.Wire.ok: ready,
            GarminDose.Wire.why: why
        ]
        sendDoseMessage(reply, to: app)
    }

    /// A "result" (the request was refused, or accepted and REQUESTED) or a "final" (the pump's answer).
    private func sendDoseReply(type: String, ok: Bool, why: String, to app: IQApp) {
        let reply: [String: Any] = [
            GarminDose.Wire.type: type,
            GarminDose.Wire.ok: ok,
            GarminDose.Wire.why: why
        ]
        sendDoseMessage(reply, to: app)
    }

    /// Sends one answer to the dose app, on the main thread like the stock faces' sends. No retry: the watch
    /// app has its own timeout and says so.
    private func sendDoseMessage(_ message: [String: Any], to app: IQApp) {
        let kind = (message[GarminDose.Wire.type] as? String) ?? "?"
        DispatchQueue.main.async { [weak self] in
            self?.connectIQ?.sendMessage(
                message,
                to: app,
                progress: { _, _ in },
                completion: { result in
                    switch result {
                    case .success:
                        debug(.watchManager, "Garmin dose: answer '\(kind)' sent")
                    default:
                        debug(.watchManager, "Garmin dose: answer '\(kind)' FAILED to send")
                    }
                }
            )
        }
    }
}

extension BaseGarminManager: SettingsObserver {
    /// Called whenever TrioSettings changes (e.g., user toggles mg/dL vs. mmol/L, watchface selection, etc.).
    /// Compares previous vs current settings to determine what changed and responds appropriately.
    /// - Parameter _: The updated TrioSettings instance.
    func settingsDidChange(_: TrioSettings) {
        let currentGarminSettings = settingsManager.settings.garminSettings
        let currentUnits = settingsManager.settings.units
        let currentColorScheme = settingsManager.settings.glucoseColorScheme

        // Detect what specifically changed
        let unitsChanged = currentUnits != units
        let colorSchemeChanged = currentColorScheme != glucoseColorScheme
        let watchfaceChanged = currentGarminSettings.watchface != previousGarminSettings.watchface
        let datafieldChanged = currentGarminSettings.datafield != previousGarminSettings.datafield
        let watchfaceDataEnabledChanged = currentGarminSettings.isWatchfaceDataEnabled != previousGarminSettings
            .isWatchfaceDataEnabled
        let displayAttributesChanged = currentGarminSettings.primaryAttributeChoice != previousGarminSettings
            .primaryAttributeChoice ||
            currentGarminSettings.secondaryAttributeChoice != previousGarminSettings.secondaryAttributeChoice

        // Update stored values
        units = currentUnits
        glucoseColorScheme = currentColorScheme

        // Re-register devices only if watchface/datafield configuration changed
        if watchfaceChanged || datafieldChanged || watchfaceDataEnabledChanged {
            debugGarmin("Garmin: Watchface/datafield config changed - re-registering devices")
            if !devices.isEmpty {
                registerDevices(devices)
            }
        }

        // Send update for settings that affect displayed data
        // Watchface/datafield changes only need re-registration, not data update
        // Disabling watchface data doesn't need an update (nothing to send to)
        let watchfaceDataJustEnabled = watchfaceDataEnabledChanged && currentGarminSettings.isWatchfaceDataEnabled

        if watchfaceDataJustEnabled {
            // Send immediately when watchface data is enabled - user wants to see data now
            if debugWatchState {
                debug(.watchManager, "Garmin: Watchface data enabled - sending update immediately")
            }
            triggerWatchStateUpdate(triggeredBy: "Settings")
        } else if unitsChanged || displayAttributesChanged || colorSchemeChanged {
            // Throttle other settings changes in case user makes multiple changes
            if debugWatchState {
                debug(.watchManager, "Garmin: Settings changed - scheduling throttled update")
            }
            sendSettingsUpdateThrottled()
        }

        // Store current Garmin settings for next comparison
        previousGarminSettings = currentGarminSettings
    }
}

extension BaseGarminManager: BGTargetsObserver {
    /// Called when the glucose target profile is edited.
    /// - Parameter _: The updated targets, re-read from storage during preparation.
    func bgTargetsDidChange(_: BGTargets) {
        if debugWatchState {
            debug(.watchManager, "Garmin: Glucose targets changed - scheduling throttled update")
        }
        sendSettingsUpdateThrottled()
    }
}
