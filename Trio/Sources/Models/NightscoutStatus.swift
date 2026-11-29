import Foundation

struct NightscoutStatus: JSON {
    let device: String
    let openaps: OpenAPSStatus
    let pump: NSPumpStatus
    let uploader: Uploader
}

struct OpenAPSStatus: JSON {
    let iob: IOBEntry?
    let suggested: Determination?
    let enacted: Determination?
    let version: String
    let recommendedBolus: Decimal?
    /// Raw value, not the localized name: followers parse this.
    let dosingMode: String
}

struct NSPumpStatus: JSON {
    let clock: Date
    let battery: Battery?
    let reservoir: Decimal?
    let status: PumpStatus?
    let bolusIncrement: Decimal
}

struct Uploader: JSON {
    let batteryVoltage: Decimal?
    let battery: Int
    let isCharging: Bool?
}

struct NightscoutTimevalue: JSON {
    let time: String
    let value: Decimal
    let timeAsSeconds: Int?
}

struct ScheduledNightscoutProfile: JSON {
    let dia: Decimal
    let carbs_hr: Int
    let delay: Decimal
    let timezone: String
    let target_low: [NightscoutTimevalue]
    let target_high: [NightscoutTimevalue]
    let sens: [NightscoutTimevalue]
    let basal: [NightscoutTimevalue]
    let carbratio: [NightscoutTimevalue]
    let units: String
}

struct NightscoutProfileStore: JSON {
    let defaultProfile: String
    let startDate: Date
    let mills: Int
    let units: String
    let enteredBy: String
    let store: [String: ScheduledNightscoutProfile]
    let bundleIdentifier: String
    let deviceToken: String
    let isAPNSProduction: Bool
    let overridePresets: [NightscoutPresetOverride]?
    let teamID: String
    let expirationDate: Date?
    /// Custom (read-only reporting): algorithm and pump limit settings, plus the build, for outside analysis.
    /// Nightscout stores unknown profile fields untouched; nothing reads this back into Trio.
    var trioSettings: NightscoutTrioSettingsSnapshot? = nil
}

struct NightscoutTrioSettingsSnapshot: JSON {
    let preferences: Preferences
    let pumpSettings: PumpSettings
    /// App-level settings (fat/protein conversion, bolus calculator factors, dosing mode, display options).
    let appSettings: TrioSettings
    let appVersion: String
    let branchAndSha: String
    /// Private-build settings kept outside Trio's own preferences and app settings: safe mode, the add-on
    /// switches, the appearance, and the state of the brief and the Health sync. Part of the fingerprint (without
    /// its timestamps, see `BaysylAddOnState.fingerprintForm`), so a change re-sends the profile.
    var baysyl: BaysylAddOnState? = nil
    /// The saved temp target presets, in the order the app lists them. Read-only reporting; part of the
    /// fingerprint, so adding, editing, reordering or deleting a preset re-sends the profile. Nil when the
    /// presets could not be read. (Saved override presets are in the profile's own `overridePresets`.)
    var tempTargetPresets: [NightscoutTempTargetPreset]? = nil
}

/// One saved temp target preset as reported in the `trioSettings` snapshot. Read-only: nothing reads this
/// back into Trio, and reporting it starts, stops or changes no temp target.
struct NightscoutTempTargetPreset: JSON, Equatable {
    let name: String
    /// Target in mg/dL, as stored.
    let target: Decimal?
    /// Duration in minutes.
    let duration: Decimal?
    /// The preset's own half-basal target in mg/dL (what its sensitivity percentage is derived from).
    /// Absent when the preset uses the "Half Basal Exercise Target" preference.
    let halfBasalTarget: Decimal?

    /// Pure mapping from the stored values. A stored 0 stands for "not set", as Trio treats it.
    static func make(
        name: String?,
        target: Decimal?,
        duration: Decimal?,
        halfBasalTarget: Decimal?
    ) -> NightscoutTempTargetPreset {
        func set(_ value: Decimal?) -> Decimal? { value.flatMap { $0 == 0 ? nil : $0 } }
        return NightscoutTempTargetPreset(
            name: name ?? "",
            target: set(target),
            duration: set(duration),
            halfBasalTarget: set(halfBasalTarget)
        )
    }
}

struct NightscoutPresetOverride: JSON {
    let name: String
    let duration: Decimal?
    let percentage: Double?
    let target: Decimal?
}
