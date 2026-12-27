import SwiftUI

/// Switches for the private-build add-ons, and the safe-mode line when the launch guard has turned them off.
///
/// Appearance and reporting only: none of these switches changes a therapy setting or anything the loop reads.
/// The one exception is the last section, `GarminDoseSettingsSection` (Garmin test bolus, off by default).
struct BaysylAddOnsSettingsSection: View {
    @AppStorage(BaysylAddOns.widgetFeedKey) private var widgetFeed = true
    @AppStorage(BaysylAddOns.watchExtrasKey) private var watchExtras = true
    @AppStorage(BaysylAddOns.briefKey) private var brief = false
    @AppStorage(BaysylAddOns.spokenAlertsKey) private var spokenAlerts = false
    @AppStorage(BaysylAddOns.speakLowsKey) private var speakLows = true
    @AppStorage(BaysylAddOns.speakLoopStoppedKey) private var speakLoopStopped = true
    @AppStorage(BaysylAddOns.respectSilentModeKey) private var respectSilentMode = true
    @AppStorage(BaysylAddOns.coffeeButtonKey) private var coffeeButton = true
    @AppStorage(BaysylAddOns.quietNoticeKey) private var quietNotice = true
    @AppStorage(BaysylAddOns.sensorMarkersKey) private var sensorMarkers = true
    @AppStorage(BaysylAddOns.sensorLifeKey) private var sensorLife = true
    @AppStorage(BaysylAddOns.settingsSuggestionsKey) private var settingsSuggestions = true

    @State private var safeMode = BaysylLaunchGuard.shared.info.safeMode
    @State private var failures = BaysylLaunchGuard.shared.info.safeModeFailures
    @State private var showingFolderPicker = false
    @State private var briefLine = ""

    static let widgetTitle = "Glucose widgets"
    static let watchTitle = "Watch extras"
    static let clearTitle = "Turn add-ons back on"
    static let footnote =
        "Glucose widgets feeds the home-screen and lock-screen widgets. Watch extras keeps the watch up to date "
            + "while its app is closed and adds the Today and Baysyl pages. Turning one off returns that part to "
            + "stock Trio."

    static let coffeeTitle = "Coffee button"
    static let coffeeFootnote =
        "Shows a Coffee button with the meal preset buttons. A tap sends the note \"Coffee: with cream\" to "
            + "Nightscout. It adds no carbs and no insulin, and Trio does not use it for anything."

    static let sensorLifeTitle = "Sensor life"
    static let sensorLifeFootnote =
        "Shows how long the CGM sensor has left under the glucose reading on Home, in hours and as eight binary "
            + "digits: green with a day or more left, amber under 24 hours, red under 6 hours and in the grace "
            + "period. Uses the times the sensor already reports (Dexcom G5, G6 and G7); nothing is shown for a "
            + "CGM that reports no end. Display only."

    static let sensorMarkersTitle = "Sensor changes on the chart"
    static let sensorMarkersFootnote =
        "Marks on the Home chart where the CGM sensor was changed and where its session ends (for a Dexcom G7, "
            + "10 days and the 12-hour grace period after the start), and shades the warm-up. Uses the times the "
            + "sensor already reports; nothing is drawn for a CGM that reports no start. Display only."

    static let settingsSuggestionsTitle = "Settings suggestions"
    static let settingsSuggestionsFootnote =
        "Adds History and Baysyl suggestion buttons to the Basal Rates, Insulin Sensitivities and Carb Ratios "
            + "editors. A past version or a suggestion from the Baysyl brief is shown old against new first, and "
            + "Load into editor only fills the editor: nothing changes until you press Save there. Suggestions need "
            + "Baysyl brief on. The last 50 saves of each schedule are kept on this phone."

    static let briefTitle = "Baysyl brief"
    static let chooseFolderTitle = "Choose folder"
    static let briefFootnote =
        "Reads brief.json from the folder you choose (read only) and shows it on Baysyl recommends, and on the "
            + "watch when Watch extras is on. Read when Trio is opened and every 15 minutes while it stays open."

    static let quietTitle = "Tell me when Baysyl goes quiet"
    static let quietFootnote =
        "If the newest brief Trio has read is over an hour old, the brief says \"Baysyl quiet since\" and the "
            + "time, and Trio sends one ordinary notification (never between 11 pm and 6 am). Trio only learns "
            + "this when it reads the brief, so it needs Trio to have been opened. Nothing else changes."

    static let spokenTitle = "Spoken alerts"
    static let speakLowsTitle = "Speak lows"
    static let speakLoopTitle = "Speak when the loop stops"
    static let respectSilentTitle = "Respect silent mode"
    static let testVoiceTitle = "Test voice"
    static let spokenFootnote =
        "Says a reading under 70 out loud (at most every 5 minutes) and says when Trio has not looped for 20 "
            + "minutes. Your alarms are not changed, and nothing is spoken while a Trio alarm is sounding."
    static let respectSilentFootnote =
        "With this on, Trio speaks only while it is open on screen. Turn it off to hear lows with the phone "
            + "locked or in your pocket."

    static func safeModeLine(failures: Int) -> String {
        "Safe mode: add-ons are off because Trio failed to start \(max(0, failures)) times"
    }

    /// The line under "Choose folder": the folder, when a brief was last read, and any problem.
    static func briefStatusLine(folderName: String?, lastRead: Date?, status: String) -> String {
        guard let folderName else { return "No folder chosen." }
        var parts = ["Folder: \(folderName)."]
        if let lastRead {
            parts.append("Last brief read \(BaysylBriefFormat.time(lastRead)).")
        } else if status.isEmpty {
            parts.append("No brief read yet.")
        }
        if !status.isEmpty { parts.append(status) }
        return parts.joined(separator: " ")
    }

    var body: some View {
        Section {
            if safeMode {
                Text(verbatim: Self.safeModeLine(failures: failures))
                Button {
                    BaysylLaunchGuard.shared.clearSafeMode()
                    refresh()
                    BaysylSpeechService.shared.startIfNeeded()
                    BaysylBriefService.userChanged()
                    BaysylQuietService.shared.startIfNeeded()
                    BaysylOutboxPump.shared.startIfNeeded()
                    WorkoutMarkerService.poke(force: true)
                    // Garmin test bolus: registers the watch app again only if its switch is on.
                    Foundation.NotificationCenter.default.post(name: GarminDose.switchChanged, object: nil)
                } label: {
                    Text(verbatim: Self.clearTitle)
                }
            }
            Toggle(isOn: $widgetFeed) {
                Text(verbatim: Self.widgetTitle)
            }
            .disabled(safeMode)
            Toggle(isOn: $watchExtras) {
                Text(verbatim: Self.watchTitle)
            }
            .disabled(safeMode)
        } footer: {
            Text(verbatim: Self.footnote)
        }
        .onAppear { refresh() }

        Section {
            Toggle(isOn: $coffeeButton) {
                Text(verbatim: Self.coffeeTitle)
            }
            .disabled(safeMode)
        } footer: {
            Text(verbatim: Self.coffeeFootnote)
        }

        Section {
            Toggle(isOn: $sensorMarkers) {
                Text(verbatim: Self.sensorMarkersTitle)
            }
            .disabled(safeMode)
        } footer: {
            Text(verbatim: Self.sensorMarkersFootnote)
        }

        Section {
            Toggle(isOn: $sensorLife) {
                Text(verbatim: Self.sensorLifeTitle)
            }
            .disabled(safeMode)
        } footer: {
            Text(verbatim: Self.sensorLifeFootnote)
        }

        Section {
            Toggle(isOn: $settingsSuggestions) {
                Text(verbatim: Self.settingsSuggestionsTitle)
            }
            .disabled(safeMode)
        } footer: {
            Text(verbatim: Self.settingsSuggestionsFootnote)
        }

        Section {
            Toggle(isOn: $brief) {
                Text(verbatim: Self.briefTitle)
            }
            .disabled(safeMode)
            Button {
                showingFolderPicker = true
            } label: {
                Text(verbatim: Self.chooseFolderTitle)
            }
            .disabled(safeMode || !brief)
            Text(verbatim: briefLine)
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        } footer: {
            Text(verbatim: Self.briefFootnote)
        }
        .onChange(of: brief) { _, isOn in
            if isOn {
                BaysylBriefService.userChanged()
                BaysylQuietService.shared.startIfNeeded()
            }
        }
        .onReceive(
            Foundation.NotificationCenter.default.publisher(for: BaysylBriefStore.didChange).receive(on: DispatchQueue.main)
        ) { _ in refresh() }
        .sheet(isPresented: $showingFolderPicker) {
            BaysylFolderPicker { url in
                BaysylBriefService.shared.userChoseFolder(url)
            }
        }

        // Its own section, so the sentence about what the switch does sits directly under it.
        Section {
            Toggle(isOn: $quietNotice) {
                Text(verbatim: Self.quietTitle)
            }
            .disabled(safeMode || !brief)
        } footer: {
            Text(verbatim: Self.quietFootnote)
        }
        .onChange(of: quietNotice) { _, isOn in
            if isOn { BaysylQuietService.shared.startIfNeeded() }
        }

        Section {
            Toggle(isOn: $spokenAlerts) {
                Text(verbatim: Self.spokenTitle)
            }
            .disabled(safeMode)
            Toggle(isOn: $speakLows) {
                Text(verbatim: Self.speakLowsTitle)
            }
            .disabled(safeMode || !spokenAlerts)
            Toggle(isOn: $speakLoopStopped) {
                Text(verbatim: Self.speakLoopTitle)
            }
            .disabled(safeMode || !spokenAlerts)
            Button {
                BaysylSpeaker.shared.speak(
                    BaysylSpeechWording.sample,
                    audio: BaysylSpeechAudio.mode(respectSilentMode: respectSilentMode)
                )
            } label: {
                Text(verbatim: Self.testVoiceTitle)
            }
            .disabled(safeMode || !spokenAlerts)
        } footer: {
            Text(verbatim: Self.spokenFootnote)
        }
        .onChange(of: spokenAlerts) { _, isOn in
            if isOn { BaysylSpeechService.shared.startIfNeeded() }
        }

        // Its own section, so the sentence about what the switch really does sits directly under it.
        Section {
            Toggle(isOn: $respectSilentMode) {
                Text(verbatim: Self.respectSilentTitle)
            }
            .disabled(safeMode || !spokenAlerts)
        } footer: {
            Text(verbatim: Self.respectSilentFootnote)
        }

        // Garmin test bolus (0.1 U proof of concept): its own section, last, off by default.
        GarminDoseSettingsSection(safeMode: safeMode)
    }

    private func refresh() {
        let info = BaysylLaunchGuard.shared.info
        safeMode = info.safeMode
        failures = info.safeModeFailures
        let store = BaysylBriefStore.shared
        briefLine = Self.briefStatusLine(
            folderName: store.folderName,
            lastRead: store.lastGoodReadAt,
            status: store.status
        )
    }
}
