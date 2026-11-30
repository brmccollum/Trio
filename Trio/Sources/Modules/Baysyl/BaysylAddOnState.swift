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

    /// This state as it enters the settings fingerprint: without the parts that change on every sync, so a
    /// sync does not re-send the profile, while a change of result (ok, no permission requested, ...) does.
    var fingerprintForm: BaysylAddOnState {
        var copy = self
        copy.health = health.map { HealthShareStatus(lastAttempt: nil, result: $0.result, detail: "", queued: 0) }
        copy.briefLastRead = nil
        copy.briefAgeMinutes = nil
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
        BaysylAddOns.sensorMarkersKey: true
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
            maxHeartRateSource: heart.source.rawValue
        )
    }

    /// The app's state right now. A few UserDefaults reads and one short lock; no I/O of its own.
    static var current: BaysylAddOnState {
        var state = current(defaults: .standard, safeMode: BaysylLaunchGuard.shared.isSafeMode)
            .withBriefState(defaults: .standard)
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
        return (
            [
                "widgets \(word(widgetFeed))",
                "watch \(word(watchExtras))",
                "health \(word(healthShare))",
                "health days \(word(healthDays))",
                "brief \(word(brief))",
                "brief folder \(briefFolderChosen ? "chosen" : "none")"
            ] + (quietNotice.map { ["quiet notice \(word($0))"] } ?? []) + [
                "speech \(word(spokenAlerts))",
                "speak lows \(word(speakLows))",
                "speak loop \(word(speakLoopStopped))",
                "silent mode \(respectSilentMode ? "respected" : "ignored")",
                "theme \(word(offworldTheme))"
            ] + (coffeeButton.map { ["coffee \(word($0))"] } ?? [])
                + (sensorMarkers.map { ["sensor markers \(word($0))"] } ?? [])
                + (workoutMarkers.map { ["workout markers \(word($0))"] } ?? [])
        )
        .joined(separator: ", ") + (health.map { "; health sync: \($0.line)" } ?? "")
    }
}
