import SwiftUI

/// The settings rows for the Garmin test bolus (0.1 U proof of concept): the switch (off by default, held off
/// in safe mode), the 4-digit code, and a status line. Shown at the end of the add-on switches.
///
/// The code is typed here, checked to be four digits, and handed straight to the Keychain
/// (`GarminDoseCodeStore`). It is never shown again, never logged and never uploaded.
struct GarminDoseSettingsSection: View {
    let safeMode: Bool

    @AppStorage(BaysylAddOns.garminTestBolusKey) private var enabled = false
    @State private var entry = ""
    @State private var statusLine = ""

    static let title = "Garmin test bolus (0.1 U)"
    static let codePrompt = "New 4-digit code"
    static let saveTitle = "Save code"
    static let clearTitle = "Remove code"
    static let sameDigitsWarning = "Four equal digits (like 0000) are not accepted: choose another code."

    /// What to say about the digits being typed, if anything. Pure.
    static func entryWarning(_ entry: String) -> String? {
        GarminDose.isFourDigits(entry) && !GarminDose.isValidCode(entry) ? sameDigitsWarning : nil
    }

    /// Joined from an array (not a chain of +) so the type checker has nothing to search on the slow runner.
    static let footnoteLines: [String] = [
        "Proof of concept. Lets the Baysyl dose app on your Garmin watch ask Trio for one bolus of exactly 0.1 U.",
        "Trio delivers it with its normal bolus code and limits.",
        "The watch must send the code you set here; the amount cannot be changed from the watch.",
        "Refused unless: this switch is on, the loop ran in the last 15 minutes,",
        "the newest sensor reading is under 12 minutes old, 100 mg/dL or higher and not falling fast,",
        "no bolus is running, max IOB and max bolus allow it, Trio's own bolus safety check agrees",
        "(it refuses for about 6 minutes after any bolus, an automatic one included),",
        "the last accepted request was over 10 minutes ago and there were fewer than 3 in 24 hours.",
        "Five wrong codes in a row lock it until you set the code again. Off in safe mode.",
        "Each accepted request writes a Note to Nightscout."
    ]
    static let footnote: String = footnoteLines.joined(separator: " ")

    /// The line under the code field. Pure.
    static func status(codeSet: Bool, wrongProofs: Int, acceptedInDay: Int) -> String {
        var parts: [String] = [codeSet ? "Code set." : "No code set: nothing can be requested."]
        if wrongProofs >= GarminDose.wrongProofLimit {
            parts.append("Locked after \(wrongProofs) wrong codes: set the code again.")
        } else if wrongProofs > 0 {
            parts.append("Wrong codes in a row: \(wrongProofs).")
        }
        parts.append("Accepted in the last 24 hours: \(acceptedInDay) of \(GarminDose.dailyLimit).")
        return parts.joined(separator: " ")
    }

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Text(verbatim: Self.title)
            }
            .disabled(safeMode)
            SecureField(Self.codePrompt, text: $entry)
                .keyboardType(.numberPad)
                .disabled(safeMode)
            Button {
                if GarminDoseCodeStore.save(entry) {
                    GarminDoseGate.shared.codeWasSet()
                }
                entry = ""
                refresh()
            } label: {
                Text(verbatim: Self.saveTitle)
            }
            .disabled(safeMode || !GarminDose.isValidCode(entry))
            if let warning = Self.entryWarning(entry) {
                Text(verbatim: warning)
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
            Button(role: .destructive) {
                GarminDoseCodeStore.clear()
                // Also clears the ledger of accepted requests and the wrong-code count.
                GarminDoseGate.shared.codeWasRemoved()
                entry = ""
                refresh()
            } label: {
                Text(verbatim: Self.clearTitle)
            }
            Text(verbatim: statusLine)
                .font(.footnote)
                .foregroundStyle(Color.secondary)
        } footer: {
            Text(verbatim: Self.footnote)
        }
        .onAppear { refresh() }
        .onChange(of: enabled) { _, _ in
            // The Garmin manager starts or stops listening to the watch app.
            Foundation.NotificationCenter.default.post(name: GarminDose.switchChanged, object: nil)
        }
    }

    private func refresh() {
        let gate = GarminDoseGate.shared
        let now = Date()
        // Every entry the gate still counts, on either clock.
        let inDay = gate.acceptedTimes(now: now).count
        statusLine = Self.status(
            codeSet: GarminDoseCodeStore.isSet,
            wrongProofs: gate.wrongProofs,
            acceptedInDay: inDay
        )
    }
}
