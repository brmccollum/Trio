import SwiftUI

/// The switches for "Share sleep and workouts" and, under it, "Heart rate and activity". Both off by default.
///
/// Turning one on shows the Apple Health read-permission sheet (first time only, and only for the types that
/// switch reads) and starts a sync. The sheet is only ever asked for from a switch or from the "Allow Health
/// access" button below, never by a sync. While a switch is off nothing it covers is asked of Health and
/// nothing is uploaded. Neither changes a therapy setting.
struct HealthShareSettingsSection: View {
    @AppStorage(HealthShareDefaultsStore.enabledKey) private var isEnabled = false
    @AppStorage(HealthShareDefaultsStore.daysEnabledKey) private var isDaysEnabled = false

    @AppStorage(BaysylAddOns.workoutMarkersKey) private var workoutMarkers = true
    @AppStorage(BaysylAddOns.sleepMarkersKey) private var sleepMarkers = true

    /// "Maximum heart rate": 0 is Auto.
    @AppStorage(HeartZoneSettings.storedKey) private var maxHeartRate = 0
    @AppStorage(HeartZoneSettings.autoValueKey) private var autoMaxHeartRate = 0
    @State private var maxHeartRateText = ""
    @FocusState private var maxHeartRateFocused: Bool

    /// The user's own zone boundaries ("" while the zones follow the maximum heart rate) and their source.
    @AppStorage(HeartZoneSettings.zonesKey) private var storedZones = ""
    @AppStorage(HeartZoneSettings.zonesSourceKey) private var storedZonesSource = ""
    @State private var zoneTexts = ["", "", "", ""]
    /// The boundaries this view last wrote into the fields itself: typing is what differs from them.
    @State private var zoneFilled: [Int] = []
    @State private var zoneNote = ""
    @State private var readingResting = false
    @FocusState private var zoneFocus: Int?

    @State private var safeMode = BaysylLaunchGuard.shared.isSafeMode
    @State private var needsAccess = false
    @State private var statusLine = ""

    static let title = "Share sleep and workouts"
    static let daysTitle = "Heart rate and activity"
    static let allowTitle = "Allow Health access"
    static let footnote =
        "Reads your sleep and workouts from Apple Health (read only) and sends them to your Nightscout site as "
            + "notes. Heart rate and activity adds a daily summary: heart rate, heart rate variability, steps and "
            + "active energy, with past days sent a few at a time. "
            + "Needs Nightscout upload turned on. While a switch is off, nothing it covers is read or sent."

    static let workoutMarkersTitle = "Workouts on the chart"
    static let workoutMarkersFootnote =
        "Shades each Apple Health workout on the Home chart and labels it with its kind and length (read only; "
            + "nothing is sent anywhere). A workout appears once it has ended and Health has it. Uses the Health "
            + "access given to Share sleep and workouts; if that was never allowed, nothing is shown."

    static let sleepMarkersTitle = "Sleep on chart"
    static let sleepMarkersFootnote =
        "Shades each Apple Health sleep period on the Home chart; touch and hold the chart inside one to see "
            + "its length and times (read only; nothing more is sent anywhere). A night appears once Health "
            + "has it, usually after you wake. Needs Share sleep and workouts to be on and allowed; otherwise "
            + "nothing is read or shown."

    static let maxHeartRateTitle = "Maximum heart rate"
    static let maxHeartRatePlaceholder = "Auto"
    static let maxHeartRateInvalid = "Type a number from 120 to 220, or leave it empty for Auto."
    static let maxHeartRateFootnote =
        "Sets the five heart-rate zones shown on a workout's label and the height of its red heart-rate line "
            + "(Z1 under 60% of the maximum, Z2 60 to 70, Z3 70 to 80, Z4 80 to 90, Z5 90 and over). Leave it "
            + "empty for Auto. The line needs Heart rate and activity to have been allowed. Display only."

    static let zonesTitle = "Heart-rate zones"
    static let zoneRowTitles = ["Z2 starts at", "Z3 starts at", "Z4 starts at", "Z5 starts at"]
    static let zonesInvalid =
        "Four whole numbers from 60 to 230, each higher than the one before. Nothing is changed until they are."
    static let zonesResetTitle = "Reset from max heart rate"
    static let zonesRestingTitle = "From resting heart rate"
    static let zonesFootnote =
        "Where each zone begins, in beats per minute. They start as 60, 70, 80 and 90% of the maximum heart rate "
            + "above; type your own to change them. From resting heart rate fills them once from your average "
            + "resting heart rate in Apple Health over the last 30 days (60, 70, 80 and 90% of the way from resting "
            + "to maximum); it reads Health only when you press it and needs Heart rate and activity to have "
            + "been allowed. Typed or filled zones stay as they are until you change or reset them. Display only."
    static let restingDays = 30

    /// The line under the zone fields that says where the numbers came from.
    static func zonesSourceLine(_ source: HeartZones.ZoneSource) -> String {
        switch source {
        case .percent: return "In use: percent of the maximum heart rate."
        case .custom: return "In use: your numbers."
        case .resting: return "In use: filled from your resting heart rate."
        }
    }

    /// What "From resting heart rate" says when it is done. Pure.
    static func restingNote(resting: Int?, maximumHeartRate: Int, accessAsked: Bool) -> String {
        guard accessAsked else { return "Heart rate and activity has not been allowed, so nothing was read." }
        guard let resting else { return "Apple Health has no resting heart rate for the last \(restingDays) days." }
        guard HeartZones.restingBounds(resting: resting, maximumHeartRate: maximumHeartRate) != nil else {
            return "Resting \(resting) and maximum \(maximumHeartRate) do not give usable zones. Nothing was changed."
        }
        return "Filled from resting \(resting) (\(restingDays)-day average) and maximum \(maximumHeartRate)."
    }

    /// "Last sync Nov 28, 4:35 AM: ok, uploaded 1". Empty until a sync has been tried.
    static func statusLine(_ status: HealthShareStatus, safeMode: Bool) -> String {
        if safeMode { return "Safe mode: nothing is read or sent until add-ons are turned back on." }
        guard let attempt = status.lastAttempt else { return "" }
        let time = attempt.formatted(date: .abbreviated, time: .shortened)
        return "Last sync \(time): \(status.result)\(status.detail.isEmpty ? "" : ", " + status.detail)"
    }

    var body: some View {
        Section {
            Toggle(isOn: $isEnabled) {
                Text(verbatim: Self.title)
            }
            // A switch turned on in safe mode could not ask Health for access, and nothing said so.
            .disabled(safeMode)
            Toggle(isOn: $isDaysEnabled) {
                Text(verbatim: Self.daysTitle)
            }
            .disabled(!isEnabled || safeMode)
            if needsAccess, !safeMode {
                Button {
                    Task.detached(priority: .utility) {
                        _ = await HealthShareService.shared.accessRequestedByUser()
                        await refresh()
                    }
                } label: {
                    Text(verbatim: Self.allowTitle)
                }
            }
            if isEnabled, !statusLine.isEmpty {
                Text(verbatim: statusLine)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        } footer: {
            Text(verbatim: Self.footnote)
        }
        .task { await refresh() }
        .onChange(of: isEnabled) { _, isOn in
            // Display only: turned off, the sleep periods the chart holds are cleared (nothing is read).
            if !isOn { SleepMarkerService.poke(force: true) }
            guard isOn, BaysylAddOns.healthShare else { return }
            Task.detached(priority: .utility) {
                _ = await HealthShareService.shared.enabledByUser()
                await refresh()
            }
        }
        .onChange(of: isDaysEnabled) { _, isOn in
            guard isOn, isEnabled, BaysylAddOns.healthShare else { return }
            Task.detached(priority: .utility) {
                _ = await HealthShareService.shared.daysEnabledByUser()
                await refresh()
            }
        }

        // Its own section, so the sentence about what the switch does sits directly under it.
        Section {
            Toggle(isOn: $workoutMarkers) {
                Text(verbatim: Self.workoutMarkersTitle)
            }
            .disabled(safeMode)
        } footer: {
            Text(verbatim: Self.workoutMarkersFootnote)
        }
        // Either way: on reads Health again, off clears what the chart holds. Never asks for access.
        .onChange(of: workoutMarkers) { _, _ in WorkoutMarkerService.poke(force: true) }

        Section {
            Toggle(isOn: $sleepMarkers) {
                Text(verbatim: Self.sleepMarkersTitle)
            }
            .disabled(safeMode || !isEnabled)
        } footer: {
            Text(verbatim: Self.sleepMarkersFootnote)
        }
        // Either way: on reads Health again, off clears what the chart holds. Never asks for access.
        .onChange(of: sleepMarkers) { _, _ in SleepMarkerService.poke(force: true) }

        Section {
            HStack {
                Text(verbatim: Self.maxHeartRateTitle)
                Spacer()
                TextField(Self.maxHeartRatePlaceholder, text: $maxHeartRateText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 90)
                    .focused($maxHeartRateFocused)
                if maxHeartRateFocused {
                    Button {
                        maxHeartRateFocused = false
                    } label: {
                        Text(verbatim: "Done")
                    }
                    .buttonStyle(.borderless)
                }
            }
            let inUse = HeartZones.inUse(stored: maxHeartRate, auto: autoMaxHeartRate)
            Text(verbatim: HeartZones.inUseLine(inUse, autoKnown: autoMaxHeartRate > 0))
                .font(.footnote)
                .foregroundStyle(Color.secondary)
            Text(verbatim: HeartZones.rangeTexts(maximumHeartRate: inUse.value).joined(separator: " \u{00B7} "))
                .font(.footnote)
                .foregroundStyle(Color.secondary)
            if HeartZones.typed(maxHeartRateText) == .invalid {
                Text(verbatim: Self.maxHeartRateInvalid)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
        } footer: {
            Text(verbatim: Self.maxHeartRateFootnote)
        }
        .onAppear { maxHeartRateText = maxHeartRate > 0 ? String(maxHeartRate) : "" }
        // While the zones follow the maximum heart rate, the fields follow it too.
        .onChange(of: maxHeartRate) { _, _ in fillZoneTexts() }
        .onChange(of: autoMaxHeartRate) { _, _ in fillZoneTexts() }
        .onChange(of: maxHeartRateText) { _, text in
            // Display only. A number outside 120 to 220 leaves the stored setting as it was.
            switch HeartZones.typed(text) {
            case .auto:
                if maxHeartRate != 0 {
                    maxHeartRate = 0
                    // Back on Auto: work the value out if it is missing or old. Never asks for access.
                    WorkoutMarkerService.poke(force: true)
                }
            case let .value(number): if maxHeartRate != number { maxHeartRate = number }
            case .invalid: break
            }
        }

        zonesSection
    }

    // MARK: Heart-rate zones (display only)

    private var zonesInUse: HeartZones.Zones {
        HeartZones.zonesInUse(
            stored: HeartZones.decode(storedZones),
            storedSource: storedZonesSource,
            maximumHeartRate: HeartZones.inUse(stored: maxHeartRate, auto: autoMaxHeartRate).value
        )
    }

    @ViewBuilder private var zonesSection: some View {
        Section {
            ForEach(0 ..< 4, id: \.self) { index in
                HStack {
                    Text(verbatim: Self.zoneRowTitles[index])
                    Spacer()
                    TextField("", text: $zoneTexts[index])
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 90)
                        .focused($zoneFocus, equals: index)
                    if zoneFocus == index {
                        Button {
                            zoneFocus = nil
                        } label: {
                            Text(verbatim: "Done")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            let zones = zonesInUse
            Text(verbatim: Self.zonesSourceLine(zones.source))
                .font(.footnote)
                .foregroundStyle(Color.secondary)
            Text(verbatim: HeartZones.rangeTexts(bounds: zones.bounds).joined(separator: " \u{00B7} "))
                .font(.footnote)
                .foregroundStyle(Color.secondary)
            if HeartZones.typedBounds(zoneTexts) == .invalid {
                Text(verbatim: Self.zonesInvalid)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
            Button {
                zoneFocus = nil
                zoneNote = ""
                storedZones = ""
                storedZonesSource = ""
                setZoneTexts(HeartZones.bounds(
                    maximumHeartRate: HeartZones.inUse(stored: maxHeartRate, auto: autoMaxHeartRate).value
                ))
            } label: {
                Text(verbatim: Self.zonesResetTitle)
            }
            .disabled(zones.source == .percent && HeartZones.typedBounds(zoneTexts) == .value(zones.bounds))
            Button {
                zoneFocus = nil
                fillFromRestingHeartRate()
            } label: {
                Text(verbatim: Self.zonesRestingTitle)
            }
            // A Health read: never in safe mode, one at a time.
            .disabled(safeMode || readingResting)
            if !zoneNote.isEmpty {
                Text(verbatim: zoneNote)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        } header: {
            Text(verbatim: Self.zonesTitle)
        } footer: {
            Text(verbatim: Self.zonesFootnote)
        }
        .onAppear { fillZoneTexts(force: true) }
        .onChange(of: zoneTexts) { _, texts in
            // Display only. Stored only when all four are valid and are not what this view filled in itself.
            guard case let .value(bounds) = HeartZones.typedBounds(texts), bounds != zoneFilled else { return }
            zoneFilled = bounds
            storedZonesSource = HeartZones.ZoneSource.custom.rawValue
            storedZones = HeartZones.encode(bounds)
            zoneNote = ""
        }
        .onChange(of: storedZones) { _, _ in fillZoneTexts() }
    }

    /// Writes the boundaries in use into the four fields. Without `force` a field being typed in is left
    /// alone, and so are fields that already say what is in use.
    private func fillZoneTexts(force: Bool = false) {
        let bounds = zonesInUse.bounds
        if !force {
            guard zoneFocus == nil, HeartZones.typedBounds(zoneTexts) != .value(bounds) else { return }
        }
        setZoneTexts(bounds)
    }

    private func setZoneTexts(_ bounds: [Int]) {
        zoneFilled = bounds
        let texts = bounds.map(String.init)
        if texts != zoneTexts { zoneTexts = texts }
    }

    /// "From resting heart rate": one read of Apple Health, on this button press only, in its own
    /// low-priority task. Never asks for Health access.
    private func fillFromRestingHeartRate() {
        guard !BaysylLaunchGuard.isRunningTests, BaysylAddOns.healthShare, !readingResting else { return }
        readingResting = true
        let maximum = HeartZones.inUse(stored: maxHeartRate, auto: autoMaxHeartRate).value
        Task.detached(priority: .utility) {
            let reader = HealthKitShareReader()
            let asked = await reader.restingHeartRateAccessWasRequested()
            var resting: Int?
            if asked {
                let daily = (try? await reader.restingHeartRates(days: Self.restingDays, now: Date())) ?? []
                resting = HeartZones.restingAverage(daily)
            }
            let found = resting
            await MainActor.run {
                readingResting = false
                zoneNote = Self.restingNote(resting: found, maximumHeartRate: maximum, accessAsked: asked)
                if let found, let bounds = HeartZones.restingBounds(resting: found, maximumHeartRate: maximum) {
                    storedZonesSource = HeartZones.ZoneSource.resting.rawValue
                    storedZones = HeartZones.encode(bounds)
                    setZoneTexts(bounds)
                }
            }
        }
    }

    /// Asks Health nothing of the user: only whether the sheet for the day types was ever answered.
    @MainActor private func refresh() async {
        safeMode = BaysylLaunchGuard.shared.isSafeMode
        statusLine = Self.statusLine(HealthShareStatusStore.load(), safeMode: safeMode)
        guard !BaysylLaunchGuard.isRunningTests else { return }
        needsAccess = await HealthShareService.shared.needsAccessRequest()
    }
}
