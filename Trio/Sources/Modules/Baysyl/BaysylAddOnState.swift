import Foundation
import UIKit

/// The state of every setting this private build adds outside Trio's own preferences and app settings,
/// as it is reported in the `trioSettings` snapshot of the Nightscout profile upload (object "baysyl") and in
/// the "Trio launch report:" Note.
///
/// Read-only reporting. Booleans, plus the state of the brief (folder name, last read, status) and of the
/// Health sync. Never a path or a bookmark. Nothing reads this back into Trio.
/// Each value is the EFFECTIVE state: a switch that safe mode is holding off is reported as off.
struct BaysylAddOnState: Codable, Equatable {
    /// The launch guard has turned the add-ons off for this run.
    let safeMode: Bool
    /// "Glucose widgets".
    let widgetFeed: Bool
    /// "Watch extras".
    let watchExtras: Bool
    /// "Share sleep and workouts" (one switch covers both).
    let healthShare: Bool
    /// "Heart rate and activity" (needs the switch above).
    let healthDays: Bool
    /// "Baysyl brief".
    let brief: Bool
    /// A folder has been chosen for the brief.
    let briefFolderChosen: Bool
    /// "Spoken alerts".
    let spokenAlerts: Bool
    /// "Speak lows" (needs "Spoken alerts").
    let speakLows: Bool
    /// "Speak when the loop stops" (needs "Spoken alerts").
    let speakLoopStopped: Bool
    /// "Respect silent mode", as stored (it is a preference of the spoken alerts, not an add-on).
    let respectSilentMode: Bool
    /// The Off-world appearance.
    let offworldTheme: Bool
    /// What the last Health sync did (state, not a setting): when, the result, notes still waiting.
    /// Only `health.result` counts towards the settings fingerprint, see `fingerprintForm`.
    var health: HealthShareStatus? = nil
    /// The NAME of the folder chosen for the brief (its last path component, as shown in Settings). Never the
    /// path or the bookmark. Absent when no folder is chosen. Part of the settings fingerprint.
    var briefFolderName: String? = nil
    /// When a brief was last read and decoded cleanly (state, not a setting). ISO 8601 in the upload.
    /// NOT part of the settings fingerprint: it changes with every new brief.
    var briefLastRead: Date? = nil
    /// The status under "Choose folder", without the folder and the time (they have their own keys):
    /// "No folder chosen.", "No brief read yet.", "ok", or the problem the last read reported.
    /// Part of the settings fingerprint, so a change of status re-sends the profile; it only changes when a
    /// read starts or stops failing.
    var briefStatus: String? = nil
    /// iOS Low Power Mode is on (device state, not a setting of this app). While it is on, the Off-world
    /// decoration does not move (no rain, no glitch). Part of the settings fingerprint: a change re-sends the
    /// profile, no more often than `NightscoutProfileReuploadPolicy.changedRetryInterval` allows.
    var lowPowerMode: Bool? = nil
    /// The iOS accessibility setting Reduce Motion is on (device state). Same effect and same reporting rule
    /// as `lowPowerMode`.
    var reduceMotion: Bool? = nil
    /// "Coffee button" (on by default; off in safe mode). Optional so a snapshot written before the switch
    /// existed still decodes; `current(defaults:safeMode:)` always fills it.
    var coffeeButton: Bool? = nil
    /// "Tell me when Baysyl goes quiet" (needs "Baysyl brief"; the sub-switch starts on). Optional for the
    /// same reason as `coffeeButton`.
    var quietNotice: Bool? = nil
    /// "Workouts on the chart" (on by default; off in safe mode). Optional for the same reason as
    /// `coffeeButton`.
    var workoutMarkers: Bool? = nil
    /// Whole minutes between the Mac's check-in in the last brief read and the moment this state was built
    /// (state, not a setting). Absent while the brief is off, no folder is chosen or no brief gave a time.
    /// NOT part of the settings fingerprint: it grows by itself.
    var briefAgeMinutes: Int? = nil
    /// "Sensor changes on the chart" (on by default; off in safe mode). Optional for the same reason as
    /// `coffeeButton`.
    var sensorMarkers: Bool? = nil
    /// When the CGM sensor session on the body began and when it is due to end (grace period included), as
    /// the CGM manager reported them to the Home chart. State, not a setting; ISO 8601 in the upload. Absent
    /// while "Sensor changes on the chart" is off and until a CGM that reports a start has been seen. They
    /// change once per sensor (see `SensorTimeline.reportTolerance`), so they are part of the fingerprint.
    var sensorStartedAt: Date? = nil
    var sensorEndsAt: Date? = nil
    /// "Maximum heart rate": the number the heart-rate zones on the chart use, as stored (not an add-on).
    /// Part of the settings fingerprint; on Auto it is worked out at most once a day.
    var maxHeartRate: Int? = nil
    /// "auto" (the highest heart rate in the workouts of the last 90 days) or "set" (typed by the user).
    var maxHeartRateSource: String? = nil
    /// The first whole heart rate of Z2, Z3, Z4 and Z5 as the chart's zone labels use them, and where they
    /// came from: "percent" (of the maximum heart rate), "custom" (typed) or "resting" (filled from the
    /// resting heart rate). Settings: part of the fingerprint.
    var heartZones: [Int]? = nil
    var heartZonesSource: String? = nil
    /// "Sensor life" (on by default; off in safe mode). Optional for the same reason as `coffeeButton`.
    var sensorLife: Bool? = nil
    /// Whole hours the sensor has left in its current phase when this state was built, and the phase
    /// ("normal", "soon", "urgent", "grace", "ended"). State, not settings; NOT part of the fingerprint.
    /// Absent while "Sensor life" is off and until a sensor that reports an end has been seen.
    var sensorHoursLeft: Int? = nil
    var sensorLifePhase: String? = nil
    /// The phone's own count of Coffee taps that queued a Note: today and the day before (local days), and
    /// the time of the last one. State, not settings; ISO 8601 in the upload. NOT part of the settings
    /// fingerprint: a tap must not re-send the profile, so these are as of the last upload (at least daily).
    var coffeeTapsToday: Int? = nil
    var coffeeTapsYesterday: Int? = nil
    var coffeeLastTapAt: Date? = nil
    /// Notes still waiting in the outbox when this state was built, and the time of the oldest. State; NOT
    /// part of the settings fingerprint.
    var noteOutboxCount: Int? = nil
    var noteOutboxOldestAt: Date? = nil
    /// "Sleep on chart" (the switch starts on; needs "Share sleep and workouts", so it is off while that is
    /// off and in safe mode). Optional for the same reason as `coffeeButton`.
    var sleepMarkers: Bool? = nil
    /// "Settings suggestions" (on by default; off in safe mode). Optional for the same reason as
    /// `coffeeButton`. Part of the settings fingerprint.
    var settingsSuggestions: Bool? = nil
    /// Saved versions kept on the phone per schedule ("basal", "isf", "cr") and the time of the newest of each.
    /// State, not settings; NOT part of the fingerprint. Absent until a schedule has been saved with the switch on.
    var settingsHistoryCounts: [String: Int]? = nil
    var settingsHistoryNewest: [String: Date]? = nil
    /// The ids of the settings suggestions in the last brief read (whatever the phone's checks made of them).
    /// State; NOT part of the fingerprint.
    var settingsSuggestionIds: [String]? = nil
    /// The id of the last suggestion a Save used, and when. State; NOT part of the fingerprint (the Save that
    /// sets it changes the schedule itself, which re-sends the profile).
    var settingsSuggestionApplied: String? = nil
    var settingsSuggestionAppliedAt: Date? = nil
    /// "Garmin test bolus (0.1 U)" (OFF by default; off in safe mode). The effective state, like the others.
    /// Optional so a snapshot written before the switch existed still decodes; `current(defaults:safeMode:)`
    /// always fills it. Part of the settings fingerprint: turning the switch on or off re-sends the profile.
    var garminTestBolus: Bool? = nil
    /// Whether a 4-digit code for the Garmin test bolus is stored on the phone. Only yes or no: the code itself
    /// is in the Keychain and is never reported. Filled by `withGarminDose`. Part of the settings fingerprint.
    var garminTestBolusCodeSet: Bool? = nil

    /// This state as it enters the settings fingerprint: without the parts that change on every sync, so a
    /// sync does not re-send the profile, while a change of result (ok, no permission requested, ...) does.
    var fingerprintForm: BaysylAddOnState {
        var copy = self
        copy.health = health.map { HealthShareStatus(lastAttempt: nil, result: $0.result, detail: "", queued: 0) }
        copy.briefLastRead = nil
        copy.briefAgeMinutes = nil
        copy.coffeeTapsToday = nil
        copy.coffeeTapsYesterday = nil
        copy.coffeeLastTapAt = nil
        copy.noteOutboxCount = nil
        copy.noteOutboxOldestAt = nil
        copy.sensorHoursLeft = nil
        copy.sensorLifePhase = nil
        copy.settingsHistoryCounts = nil
        copy.settingsHistoryNewest = nil
        copy.settingsSuggestionIds = nil
        copy.settingsSuggestionApplied = nil
        copy.settingsSuggestionAppliedAt = nil
        return copy
    }

    /// Fills the settings history and suggestion state from `defaults`. A few reads, no lock, no I/O.
    func withSettingsState(defaults: UserDefaults) -> BaysylAddOnState {
        var copy = self
        copy.settingsHistoryCounts = defaults.dictionary(forKey: BaysylSettingsLedger.countsKey) as? [String: Int]
        copy.settingsHistoryNewest = defaults.dictionary(forKey: BaysylSettingsLedger.newestKey) as? [String: Date]
        copy.settingsSuggestionIds = defaults.stringArray(forKey: BaysylBriefStore.suggestionIDsKey)
        copy.settingsSuggestionApplied = defaults.string(forKey: BaysylSettingsLedger.lastAppliedIDKey)
        copy.settingsSuggestionAppliedAt = defaults.object(forKey: BaysylSettingsLedger.lastAppliedAtKey) as? Date
        return copy
    }

    /// Fills whether a code for the Garmin test bolus is set. Pure: the caller reads the Keychain.
    func withGarminDose(codeSet: Bool) -> BaysylAddOnState {
        var copy = self
        copy.garminTestBolusCodeSet = codeSet
        return copy
    }

    /// Fills the sensor life state from the session last stored in `defaults`. A few reads, no I/O.
    func withSensorLife(defaults: UserDefaults, now: Date = Date()) -> BaysylAddOnState {
        var copy = self
        guard sensorLife == true,
              let readout = SensorLife.readout(session: SensorSessionStore.load(from: defaults), now: now)
        else { return copy }
        copy.sensorHoursLeft = readout.hours
        copy.sensorLifePhase = readout.phase.rawValue
        return copy
    }

    /// Fills the coffee count and the outbox state from `defaults`. Two small reads, no lock, no I/O.
    func withCoffeeState(defaults: UserDefaults, now: Date = Date(), calendar: Calendar = .current) -> BaysylAddOnState {
        var copy = self
        let ledger = BaysylCoffeeLedger.load(from: defaults)
        copy.coffeeTapsToday = ledger.tapsToday(now: now, calendar: calendar)
        copy.coffeeTapsYesterday = ledger.tapsYesterday(now: now, calendar: calendar)
        copy.coffeeLastTapAt = ledger.lastTap
        let waiting = BaysylNoteOutbox.waiting(in: defaults)
        copy.noteOutboxCount = waiting.count
        copy.noteOutboxOldestAt = waiting.oldest
        return copy
    }

    static let briefStatusOK = "ok"
    static let briefStatusNoFolder = "No folder chosen."
    static let briefStatusNeverRead = "No brief read yet."

    /// The brief status as reported. Pure. `problem` is the text the last read stored ("" for none).
    static func briefStatusText(folderChosen: Bool, hasRead: Bool, problem: String) -> String {
        guard folderChosen else { return briefStatusNoFolder }
        if !problem.isEmpty { return problem }
        return hasRead ? briefStatusOK : briefStatusNeverRead
    }

    /// Fills the three brief fields from the brief store's entries in `defaults`. A few reads, no I/O.
    func withBriefState(defaults: UserDefaults, now: Date = Date()) -> BaysylAddOnState {
        var copy = self
        if brief, briefFolderChosen {
            copy.briefAgeMinutes = BaysylQuiet.ageMinutes(
                checkIn: defaults.object(forKey: BaysylBriefStore.lastGoodCheckInKey) as? Date,
                now: now
            )
        }
        let lastRead = defaults.object(forKey: BaysylBriefStore.lastGoodReadAtKey) as? Date
        copy.briefFolderName = briefFolderChosen ? defaults.string(forKey: BaysylBriefStore.folderNameKey) : nil
        copy.briefLastRead = lastRead
        copy.briefStatus = Self.briefStatusText(
            folderChosen: briefFolderChosen,
            hasRead: lastRead != nil,
            problem: defaults.string(forKey: BaysylBriefStore.statusKey) ?? ""
        )
        return copy
    }

    /// Fills the two device-state fields. Pure: the caller reads the device.
    func withDeviceState(lowPowerMode: Bool, reduceMotion: Bool) -> BaysylAddOnState {
        var copy = self
        copy.lowPowerMode = lowPowerMode
        copy.reduceMotion = reduceMotion
        return copy
    }

    /// Every UserDefaults key this state is built from, with the value a missing entry stands for.
    /// `BaysylAddOnStateTests` fails when a key declared in `BaysylAddOns` is missing here.
    static let reportedDefaults: [String: Bool] = [
        BaysylAddOns.widgetFeedKey: true,
        BaysylAddOns.watchExtrasKey: true,
        HealthShareDefaultsStore.enabledKey: false,
        HealthShareDefaultsStore.daysEnabledKey: false,
        BaysylAddOns.briefKey: false,
        BaysylAddOns.spokenAlertsKey: false,
        BaysylAddOns.speakLowsKey: true,
        BaysylAddOns.speakLoopStoppedKey: true,
        BaysylAddOns.respectSilentModeKey: true,
        OffworldTheme.defaultsKey: false,
        BaysylAddOns.coffeeButtonKey: true,
        BaysylAddOns.quietNoticeKey: true,
        BaysylAddOns.workoutMarkersKey: true,
        BaysylAddOns.sensorMarkersKey: true,
        BaysylAddOns.sensorLifeKey: true,
        BaysylAddOns.sleepMarkersKey: true,
        BaysylAddOns.settingsSuggestionsKey: true,
        BaysylAddOns.garminTestBolusKey: false
    ]

    /// Reported as "is there a value", not as a switch.
    static let reportedPresenceKeys: [String] = [BaysylBriefStore.bookmarkKey]

    /// Safe mode is reported from the launch guard (stored under `BaysylLaunchGuard.Keys.safeMode`).
    static var reportedKeys: Set<String> {
        Set(reportedDefaults.keys).union(reportedPresenceKeys).union([BaysylLaunchGuard.Keys.safeMode])
    }

    static func current(defaults: UserDefaults, safeMode: Bool) -> BaysylAddOnState {
        func stored(_ key: String) -> Bool {
            (defaults.object(forKey: key) as? Bool) ?? (reportedDefaults[key] ?? false)
        }
        func addOn(_ key: String) -> Bool { !safeMode && stored(key) }

        let health = addOn(HealthShareDefaultsStore.enabledKey)
        let spoken = addOn(BaysylAddOns.spokenAlertsKey)
        let brief = addOn(BaysylAddOns.briefKey)
        let heart = HeartZoneSettings.inUse(defaults: defaults)
        let zones = HeartZoneSettings.zones(defaults: defaults)
        let sensorMarkers = addOn(BaysylAddOns.sensorMarkersKey)
        let sensor = sensorMarkers ? SensorSessionStore.load(from: defaults) : nil
        return BaysylAddOnState(
            safeMode: safeMode,
            widgetFeed: addOn(BaysylAddOns.widgetFeedKey),
            watchExtras: addOn(BaysylAddOns.watchExtrasKey),
            healthShare: health,
            healthDays: health && stored(HealthShareDefaultsStore.daysEnabledKey),
            brief: brief,
            briefFolderChosen: defaults.data(forKey: BaysylBriefStore.bookmarkKey) != nil,
            spokenAlerts: spoken,
            speakLows: spoken && stored(BaysylAddOns.speakLowsKey),
            speakLoopStopped: spoken && stored(BaysylAddOns.speakLoopStoppedKey),
            respectSilentMode: stored(BaysylAddOns.respectSilentModeKey),
            offworldTheme: stored(OffworldTheme.defaultsKey),
            coffeeButton: addOn(BaysylAddOns.coffeeButtonKey),
            quietNotice: brief && stored(BaysylAddOns.quietNoticeKey),
            workoutMarkers: addOn(BaysylAddOns.workoutMarkersKey),
            sensorMarkers: sensorMarkers,
            sensorStartedAt: sensor?.start,
            sensorEndsAt: sensor?.ends,
            maxHeartRate: heart.value,
            maxHeartRateSource: heart.source.rawValue,
            heartZones: zones.bounds,
            heartZonesSource: zones.source.rawValue,
            sensorLife: addOn(BaysylAddOns.sensorLifeKey),
            sleepMarkers: health && stored(BaysylAddOns.sleepMarkersKey),
            settingsSuggestions: addOn(BaysylAddOns.settingsSuggestionsKey),
            garminTestBolus: addOn(BaysylAddOns.garminTestBolusKey)
        )
    }

    /// The app's state right now. A few UserDefaults reads and one short lock; no I/O of its own.
    static var current: BaysylAddOnState {
        var state = current(defaults: .standard, safeMode: BaysylLaunchGuard.shared.isSafeMode)
            .withBriefState(defaults: .standard)
            .withCoffeeState(defaults: .standard)
            .withSensorLife(defaults: .standard)
            .withSettingsState(defaults: .standard)
            .withGarminDose(codeSet: GarminDoseCodeStore.isSet)
            .withDeviceState(
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                reduceMotion: UIAccessibility.isReduceMotionEnabled
            )
        if UserDefaults.standard.bool(forKey: HealthShareDefaultsStore.enabledKey) {
            state.health = HealthShareStatusStore.load()
        }
        return state
    }

    /// One line for the launch report Note, e.g. "widgets on, watch on, health off, ...".
    var reportLine: String {
        func word(_ on: Bool) -> String { on ? "on" : "off" }
        // Built step by step: as one chained expression it exceeded the type checker's time limit on the slower
        // GitHub Intel runner (build 20, first attempt).
        var parts: [String] = []
        parts.append("widgets \(word(widgetFeed))")
        parts.append("watch \(word(watchExtras))")
        parts.append("health \(word(healthShare))")
        parts.append("health days \(word(healthDays))")
        // Beside the switch it depends on (and so the line still ends with the workout markers).
        if let sleepMarkers { parts.append("sleep markers \(word(sleepMarkers))") }
        parts.append("brief \(word(brief))")
        parts.append("brief folder \(briefFolderChosen ? "chosen" : "none")")
        if let quietNotice { parts.append("quiet notice \(word(quietNotice))") }
        parts.append("speech \(word(spokenAlerts))")
        parts.append("speak lows \(word(speakLows))")
        parts.append("speak loop \(word(speakLoopStopped))")
        parts.append("silent mode \(respectSilentMode ? "respected" : "ignored")")
        parts.append("theme \(word(offworldTheme))")
        if let coffeeButton { parts.append("coffee \(word(coffeeButton))") }
        if let sensorMarkers { parts.append("sensor markers \(word(sensorMarkers))") }
        if let workoutMarkers { parts.append("workout markers \(word(workoutMarkers))") }
        // Named only while it is on, so the line reads as before for everyone who never turns it on.
        if garminTestBolus == true {
            parts.append("GARMIN TEST BOLUS ON (code \(garminTestBolusCodeSet == true ? "set" : "not set"))")
        }
        let line: String = parts.joined(separator: ", ")
        guard let health else { return line }
        return line + "; health sync: \(health.line)"
    }
}
