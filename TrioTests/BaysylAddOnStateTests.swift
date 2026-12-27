import Foundation
import Testing

@testable import Trio

/// Tests for what the private build reports about its own settings: the "baysyl" object in the `trioSettings`
/// snapshot, its part in the settings fingerprint, and the add-on line of the launch report.
@Suite("Baysyl add-on state tests") struct BaysylAddOnStateTests {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let name = "BaysylAddOnStateTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    /// Every reported switch turned on, with a folder chosen.
    private func allOn(_ defaults: UserDefaults) {
        for key in BaysylAddOnState.reportedDefaults.keys { defaults.set(true, forKey: key) }
        for key in BaysylAddOnState.reportedPresenceKeys { defaults.set(Data([1]), forKey: key) }
    }

    private func snapshot(_ state: BaysylAddOnState?) -> NightscoutTrioSettingsSnapshot {
        NightscoutTrioSettingsSnapshot(
            preferences: Preferences(),
            pumpSettings: PumpSettings(insulinActionCurve: 7, maxBolus: 6, maxBasal: 3.5),
            appSettings: TrioSettings(),
            appVersion: "1.0.2",
            branchAndSha: "branch abc1234",
            baysyl: state
        )
    }

    @Test("A fresh install: new add-ons off, older ones on, nothing chosen") func freshDefaults() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let state = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(state == BaysylAddOnState(
            safeMode: false, widgetFeed: true, watchExtras: true, healthShare: false, healthDays: false,
            brief: false, briefFolderChosen: false, spokenAlerts: false, speakLows: false,
            speakLoopStopped: false, respectSilentMode: true, offworldTheme: false, coffeeButton: true,
            quietNotice: false, workoutMarkers: true, sensorMarkers: true, maxHeartRate: 180, maxHeartRateSource: "auto",
            heartZones: [108, 126, 144, 162], heartZonesSource: "percent", sensorLife: true, sleepMarkers: false,
            settingsSuggestions: true, garminTestBolus: false
        ))
    }

    @Test("Safe mode reports every add-on off, whatever the switches say") func safeMode() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        allOn(defaults)
        let state = BaysylAddOnState.current(defaults: defaults, safeMode: true)
        #expect(state.safeMode)
        #expect(!state.widgetFeed && !state.watchExtras && !state.healthShare && !state.healthDays)
        #expect(!state.brief && !state.spokenAlerts && !state.speakLows && !state.speakLoopStopped)
        #expect(state.coffeeButton == false)
        #expect(state.workoutMarkers == false)
        #expect(state.sleepMarkers == false)
        #expect(state.garminTestBolus == false)
        // Not add-ons: reported as stored.
        #expect(state.briefFolderChosen && state.respectSilentMode && state.offworldTheme)
    }

    @Test("Sub-switches need their main switch") func subSwitches() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        allOn(defaults)
        defaults.set(false, forKey: BaysylAddOns.spokenAlertsKey)
        defaults.set(false, forKey: HealthShareDefaultsStore.enabledKey)
        let state = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(!state.speakLows && !state.speakLoopStopped && !state.healthDays)
        // "Sleep on chart" needs "Share sleep and workouts".
        #expect(state.sleepMarkers == false)
        defaults.set(true, forKey: HealthShareDefaultsStore.enabledKey)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: false).sleepMarkers == true)
    }

    @Test(
        "Sleep on chart: reported as baysyl.sleepMarkers, in the fingerprint and in the launch report"
    ) func sleepMarkersReported() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(BaysylAddOnState.reportedDefaults[BaysylAddOns.sleepMarkersKey] == true)

        // A fresh install: the switch starts on, but Health sharing is off, so the effective state is off.
        let fresh = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(fresh.sleepMarkers == false)
        #expect(fresh.reportLine.contains("health days off, sleep markers off, brief"))

        // Health sharing on: the switch's default (on) shows.
        defaults.set(true, forKey: HealthShareDefaultsStore.enabledKey)
        let on = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(on.sleepMarkers == true)
        #expect(on.reportLine.contains("sleep markers on"))
        let data = try JSONCoding.encoder.encode(snapshot(on))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let baysyl = try #require(json["baysyl"] as? [String: Any])
        #expect(baysyl["sleepMarkers"] as? Bool == true)

        // Turned off: reported off, and the profile is sent again.
        defaults.set(false, forKey: BaysylAddOns.sleepMarkersKey)
        let off = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(off.sleepMarkers == false)
        #expect(off.fingerprintForm != on.fingerprintForm)
        #expect(snapshot(off).fingerprint != snapshot(on).fingerprint)
        #expect(off.reportLine.contains("sleep markers off"))

        // Safe mode holds it off whatever is stored.
        defaults.set(true, forKey: BaysylAddOns.sleepMarkersKey)
        #expect(BaysylAddOnState.current(defaults: defaults, safeMode: true).sleepMarkers == false)

        // An object written before the switch existed still decodes, and its report line has no such word.
        var old = try #require(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(on)) as? [String: Any])
        old.removeValue(forKey: "sleepMarkers")
        let decoded = try JSONCoding.decoder.decode(
            BaysylAddOnState.self,
            from: JSONSerialization.data(withJSONObject: old)
        )
        #expect(decoded.sleepMarkers == nil)
        #expect(!decoded.reportLine.contains("sleep markers"))
    }

    @Test("Changing any reported setting changes the state and the settings fingerprint") func everyKeyCounts() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        allOn(defaults)
        let base = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        let baseFingerprint = snapshot(base).fingerprint
        #expect(!baseFingerprint.isEmpty)

        for key in BaysylAddOnState.reportedDefaults.keys.sorted() {
            defaults.set(false, forKey: key)
            let changed = BaysylAddOnState.current(defaults: defaults, safeMode: false)
            #expect(changed != base, "\(key) is not reported")
            #expect(snapshot(changed).fingerprint != baseFingerprint, "\(key) does not change the fingerprint")
            defaults.set(true, forKey: key)
        }
        for key in BaysylAddOnState.reportedPresenceKeys {
            defaults.removeObject(forKey: key)
            let changed = BaysylAddOnState.current(defaults: defaults, safeMode: false)
            #expect(snapshot(changed).fingerprint != baseFingerprint, "\(key) does not change the fingerprint")
            defaults.set(Data([1]), forKey: key)
        }
        let safe = BaysylAddOnState.current(defaults: defaults, safeMode: true)
        #expect(snapshot(safe).fingerprint != baseFingerprint)
        #expect(snapshot(nil).fingerprint != baseFingerprint)
        #expect(snapshot(base).fingerprint == baseFingerprint)
    }

    /// Fails when a UserDefaults key is added to `BaysylAddOns` (in BaysylLaunchGuard.swift) without being
    /// added to `BaysylAddOnState`. Reads the source file itself, so it needs no list kept by hand.
    @Test("Every key declared in BaysylAddOns is reported") func everyAddOnKeyIsReported() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Trio/Sources/Modules/Baysyl/BaysylLaunchGuard.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let start = try #require(text.range(of: "enum BaysylAddOns {"))
        let body = text[start.upperBound...]
        let end = try #require(body.range(of: "\n}\n"))
        let section = String(body[..<end.lowerBound])
        let pattern = try NSRegularExpression(pattern: "static let \\w+Key = \"([^\"]+)\"")
        let declared = pattern
            .matches(in: section, range: NSRange(section.startIndex..., in: section))
            .compactMap { Range($0.range(at: 1), in: section).map { String(section[$0]) } }

        #expect(declared.count >= 7, "the add-on keys were not found in the source file")
        #expect(declared.contains(BaysylAddOns.widgetFeedKey))
        for key in declared {
            #expect(BaysylAddOnState.reportedKeys.contains(key), "\(key) is declared in BaysylAddOns but not reported")
        }
    }

    @Test("The snapshot carries the object, never the folder path, and decodes without it") func snapshotJSON() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data("secret/path/to/folder".utf8), forKey: BaysylBriefStore.bookmarkKey)
        defaults.set("Baysyl", forKey: BaysylBriefStore.folderNameKey)
        defaults.set(Date(timeIntervalSince1970: 1_795_875_600), forKey: BaysylBriefStore.lastGoodReadAtKey)
        let plain = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        let state = plain.withBriefState(defaults: defaults)

        let data = try JSONCoding.encoder.encode(snapshot(state))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let baysyl = try #require(json["baysyl"] as? [String: Any])
        let switches: Set<String> = [
            "safeMode", "widgetFeed", "watchExtras", "healthShare", "healthDays", "brief", "briefFolderChosen",
            "spokenAlerts", "speakLows", "speakLoopStopped", "respectSilentMode", "offworldTheme", "coffeeButton",
            "quietNotice", "workoutMarkers", "sensorMarkers", "sensorLife", "sleepMarkers", "settingsSuggestions",
            "garminTestBolus"
        ]
        // Not switches: the maximum heart rate in use and where it came from.
        let numbers: Set<String> = ["maxHeartRate", "maxHeartRateSource", "heartZones", "heartZonesSource"]
        #expect(Set(baysyl.keys) == switches.union(numbers).union(["briefFolderName", "briefLastRead", "briefStatus"]))
        #expect(switches.allSatisfy { baysyl[$0] is Bool })
        #expect(baysyl["briefFolderChosen"] as? Bool == true)
        #expect(baysyl["briefFolderName"] as? String == "Baysyl")
        #expect(baysyl["briefStatus"] as? String == "ok")
        // The time is ISO 8601 text.
        let lastRead = try #require(baysyl["briefLastRead"] as? String)
        #expect(lastRead.hasPrefix("2026-11-28T14:20:00"))
        let whole = try #require(String(data: data, encoding: .utf8))
        #expect(!whole.contains("secret"))

        let decoded = try JSONCoding.decoder.decode(NightscoutTrioSettingsSnapshot.self, from: data)
        #expect(decoded.baysyl == state)

        // Without the brief state the object is the switches alone (as build 13 sent it), and that decodes too.
        let plainData = try JSONCoding.encoder.encode(snapshot(plain))
        let plainJSON = try #require(JSONSerialization.jsonObject(with: plainData) as? [String: Any])
        #expect(Set(try #require(plainJSON["baysyl"] as? [String: Any]).keys) == switches.union(numbers))
        #expect(try JSONCoding.decoder.decode(NightscoutTrioSettingsSnapshot.self, from: plainData).baysyl == plain)

        // A snapshot written before this field existed still decodes.
        let oldData = try JSONCoding.encoder.encode(snapshot(nil))
        let oldJSON = try #require(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        #expect(oldJSON["baysyl"] == nil)
        #expect(try JSONCoding.decoder.decode(NightscoutTrioSettingsSnapshot.self, from: oldData).baysyl == nil)
    }

    @Test("Brief state: folder name and status are reported, the status follows the last read") func briefState() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        func state() -> BaysylAddOnState {
            BaysylAddOnState.current(defaults: defaults, safeMode: false).withBriefState(defaults: defaults)
        }

        // No folder: no name, even if an old name is still stored.
        defaults.set("Old", forKey: BaysylBriefStore.folderNameKey)
        #expect(state().briefFolderName == nil)
        #expect(state().briefLastRead == nil)
        #expect(state().briefStatus == "No folder chosen.")

        let store = BaysylBriefStore(defaults: defaults)
        store.setFolder(bookmark: Data([1, 2, 3]), name: "Baysyl")
        #expect(state().briefFolderName == "Baysyl")
        #expect(state().briefStatus == "No brief read yet.")

        store.setStatus("No brief.json in that folder yet.")
        #expect(state().briefStatus == "No brief.json in that folder yet.")

        let brief = BaysylBrief(updated: nil, headline: "h", items: [], test: nil, today: nil)
        store.save(brief, readAt: Date(timeIntervalSince1970: 5000))
        store.setStatus("")
        #expect(state().briefStatus == "ok")
        #expect(state().briefLastRead == Date(timeIntervalSince1970: 5000))

        // A later failed read: the problem is reported, the last good read time stays.
        store.setStatus("brief.json is not valid JSON. Showing the last good brief.")
        #expect(state().briefStatus == "brief.json is not valid JSON. Showing the last good brief.")
        #expect(state().briefLastRead == Date(timeIntervalSince1970: 5000))

        #expect(BaysylAddOnState.briefStatusText(folderChosen: false, hasRead: true, problem: "x") == "No folder chosen.")
        #expect(BaysylAddOnState.briefStatusText(folderChosen: true, hasRead: true, problem: "") == "ok")
    }

    @Test("Fingerprint: folder name and brief status count, the last read time does not") func briefFingerprint() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = BaysylBriefStore(defaults: defaults)
        store.setFolder(bookmark: Data([1]), name: "Baysyl")
        let brief = BaysylBrief(updated: nil, headline: "h", items: [], test: nil, today: nil)
        store.save(brief, readAt: Date(timeIntervalSince1970: 5000))
        func fingerprint() -> String {
            snapshot(BaysylAddOnState.current(defaults: defaults, safeMode: false).withBriefState(defaults: defaults))
                .fingerprint
        }
        let base = fingerprint()

        // A new brief read (only the time moves): no re-upload.
        store.save(brief, readAt: Date(timeIntervalSince1970: 9000))
        #expect(fingerprint() == base)

        store.setStatus("No brief.json in that folder yet.")
        let failing = fingerprint()
        #expect(failing != base)
        store.setStatus("")
        #expect(fingerprint() == base)

        store.setFolder(bookmark: Data([1]), name: "Other")
        #expect(fingerprint() != base)
    }

    @Test("The launch report names the add-on state before the stages") func launchReport() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let state = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(
            state.reportLine ==
                "widgets on, watch on, health off, health days off, sleep markers off, brief off, brief folder none, "
                + "quiet notice off, speech off, speak lows off, speak loop off, silent mode respected, theme off, coffee on, "
                + "sensor markers on, workout markers on"
        )

        let text = BaysylLaunchReport.text(
            priorUnfinished: 2,
            safeMode: false,
            build: "b/13",
            stages: [BaysylBreadcrumb(time: 100, stage: "app init")],
            addOns: state
        )
        #expect(
            text == "Trio launch report: previous launch did not finish (2 in a row); last stage: app init; "
                + "safe mode: off; build b/13; add-ons now: \(state.reportLine); stages: app init+0s"
        )

        // The add-on line survives a stage list long enough to be cut.
        let many = (0 ..< 200).map { BaysylBreadcrumb(time: Double($0), stage: "stage number \($0)") }
        let long = BaysylLaunchReport.text(priorUnfinished: 2, safeMode: true, build: "b/13", stages: many, addOns: state)
        #expect(long.count == BaysylLaunchReport.noteLimit)
        #expect(long.contains("add-ons now: \(state.reportLine); stages:"))
    }

    // MARK: Device state and temp target presets (build 16)

    @Test("Low Power Mode and Reduce Motion are reported and change the fingerprint") func deviceState() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let plain = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        #expect(plain.lowPowerMode == nil && plain.reduceMotion == nil)

        let off = plain.withDeviceState(lowPowerMode: false, reduceMotion: false)
        let lowPower = plain.withDeviceState(lowPowerMode: true, reduceMotion: false)
        let reduced = plain.withDeviceState(lowPowerMode: false, reduceMotion: true)
        #expect(off.lowPowerMode == false && off.reduceMotion == false)
        #expect(lowPower.lowPowerMode == true && reduced.reduceMotion == true)

        let fingerprints = Set([off, lowPower, reduced].map { snapshot($0).fingerprint })
        #expect(fingerprints.count == 3)
        // Both survive the fingerprint form (they are settings-like, not timestamps).
        #expect(lowPower.fingerprintForm.lowPowerMode == true)
        #expect(reduced.fingerprintForm.reduceMotion == true)

        let data = try JSONCoding.encoder.encode(snapshot(lowPower))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let baysyl = try #require(json["baysyl"] as? [String: Any])
        #expect(baysyl["lowPowerMode"] as? Bool == true)
        #expect(baysyl["reduceMotion"] as? Bool == false)
        #expect(try JSONCoding.decoder.decode(NightscoutTrioSettingsSnapshot.self, from: data).baysyl == lowPower)

        // The live state always carries both.
        #expect(BaysylAddOnState.current.lowPowerMode != nil)
        #expect(BaysylAddOnState.current.reduceMotion != nil)
    }

    @Test("Toggling Low Power Mode re-sends the profile at most once per retry interval") func deviceStateThrottle() throws {
        let (defaults, name) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let plain = BaysylAddOnState.current(defaults: defaults, safeMode: false)
        let off = snapshot(plain.withDeviceState(lowPowerMode: false, reduceMotion: false)).fingerprint
        let on = snapshot(plain.withDeviceState(lowPowerMode: true, reduceMotion: false)).fingerprint
        let start = Date(timeIntervalSince1970: 1_795_000_000)
        func upload(_ current: String, stored: String, minutesSinceAttempt: Double) -> Bool {
            NightscoutProfileReuploadPolicy.shouldUpload(
                now: start.addingTimeInterval(minutesSinceAttempt * 60),
                lastSuccess: start,
                lastAttempt: start,
                currentFingerprint: current,
                storedFingerprint: stored
            )
        }
        // Switched on a minute after the last upload: waits. Still on after the interval: sent.
        #expect(!upload(on, stored: off, minutesSinceAttempt: 1))
        #expect(!upload(on, stored: off, minutesSinceAttempt: 14))
        #expect(upload(on, stored: off, minutesSinceAttempt: 16))
        // Switched on and back off inside the interval: nothing is sent at all.
        #expect(!upload(off, stored: off, minutesSinceAttempt: 16))
        #expect(NightscoutProfileReuploadPolicy.changedRetryInterval >= 3 * 60)
    }

    @Test("Temp target presets: reported as stored, zero means not set") func tempTargetPresetMapping() {
        let own = NightscoutTempTargetPreset.make(name: "Paddle", target: 150, duration: 90, halfBasalTarget: 140)
        #expect(own == NightscoutTempTargetPreset(name: "Paddle", target: 150, duration: 90, halfBasalTarget: 140))
        let plain = NightscoutTempTargetPreset.make(name: nil, target: 120, duration: 0, halfBasalTarget: 0)
        #expect(plain == NightscoutTempTargetPreset(name: "", target: 120, duration: nil, halfBasalTarget: nil))
        let unset = NightscoutTempTargetPreset.make(name: "x", target: nil, duration: nil, halfBasalTarget: nil)
        #expect(unset.target == nil && unset.duration == nil && unset.halfBasalTarget == nil)
    }

    @Test("Temp target presets are in the snapshot and in its fingerprint") func tempTargetPresetsInSnapshot() throws {
        let paddle = NightscoutTempTargetPreset(name: "Paddle", target: 150, duration: 90, halfBasalTarget: 140)
        let run = NightscoutTempTargetPreset(name: "Long run", target: 140, duration: 60, halfBasalTarget: nil)
        func made(_ presets: [NightscoutTempTargetPreset]?) -> NightscoutTrioSettingsSnapshot {
            var made = snapshot(nil)
            made.tempTargetPresets = presets
            return made
        }

        let data = try JSONCoding.encoder.encode(made([paddle, run]))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let list = try #require(json["tempTargetPresets"] as? [[String: Any]])
        #expect(list.count == 2)
        #expect(list[0]["name"] as? String == "Paddle")
        #expect((list[0]["target"] as? NSNumber)?.intValue == 150)
        #expect((list[0]["duration"] as? NSNumber)?.intValue == 90)
        #expect((list[0]["halfBasalTarget"] as? NSNumber)?.intValue == 140)
        #expect(Set(list[1].keys) == ["name", "target", "duration"])
        let decoded = try JSONCoding.decoder.decode(NightscoutTrioSettingsSnapshot.self, from: data)
        #expect(decoded.tempTargetPresets == [paddle, run])

        // Any edit, a reorder, an added or a removed preset changes the fingerprint; the same list does not.
        let base = made([paddle, run]).fingerprint
        #expect(made([paddle, run]).fingerprint == base)
        #expect(made([run, paddle]).fingerprint != base)
        #expect(made([paddle]).fingerprint != base)
        #expect(made([]).fingerprint != base)
        #expect(made(nil).fingerprint != made([]).fingerprint)
        let edited = NightscoutTempTargetPreset(name: "Paddle", target: 160, duration: 90, halfBasalTarget: 140)
        #expect(made([edited, run]).fingerprint != base)

        // A snapshot written before this field existed still decodes, without it.
        let oldData = try JSONCoding.encoder.encode(made(nil))
        let oldJSON = try #require(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        #expect(oldJSON["tempTargetPresets"] == nil)
        #expect(try JSONCoding.decoder.decode(NightscoutTrioSettingsSnapshot.self, from: oldData).tempTargetPresets == nil)
    }
}
