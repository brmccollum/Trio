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

    /// "Maximum heart rate": 0 is Auto.
    @AppStorage(HeartZoneSettings.storedKey) private var maxHeartRate = 0
    @AppStorage(HeartZoneSettings.autoValueKey) private var autoMaxHeartRate = 0
    @State private var maxHeartRateText = ""
    @FocusState private var maxHeartRateFocused: Bool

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

    static let maxHeartRateTitle = "Maximum heart rate"
    static let maxHeartRatePlaceholder = "Auto"
    static let maxHeartRateInvalid = "Type a number from 120 to 220, or leave it empty for Auto."
    static let maxHeartRateFootnote =
        "Sets the five heart-rate zones shown on a workout's label and the height of its red heart-rate line "
            + "(Z1 under 60% of the maximum, Z2 60 to 70, Z3 70 to 80, Z4 80 to 90, Z5 90 and over). Leave it "
            + "empty for Auto. The line needs Heart rate and activity to have been allowed. Display only."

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
    }

    /// Asks Health nothing of the user: only whether the sheet for the day types was ever answered.
    @MainActor private func refresh() async {
        safeMode = BaysylLaunchGuard.shared.isSafeMode
        statusLine = Self.statusLine(HealthShareStatusStore.load(), safeMode: safeMode)
        guard !BaysylLaunchGuard.isRunningTests else { return }
        needsAccess = await HealthShareService.shared.needsAccessRequest()
    }
}
