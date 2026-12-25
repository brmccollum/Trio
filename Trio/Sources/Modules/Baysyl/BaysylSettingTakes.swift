import SwiftUI

// Baysyl's take on one setting, shown under that setting on its own settings page (Bryan, Dec 24 2026: "I need
// this in the app on each individual settings page... see the setting, see what I can change it to, and see your
// recommendation all within the app").
//
// Display only. A take is text from the brief. It is never loaded into a setting, never read by the algorithm,
// the pump or any dosing code. The user changes the setting with Trio's own control on the same page.

/// One take: which setting (by the row's English label), a verdict, an optional suggested value, a percent, a reason.
struct BaysylSettingTake: Codable, Equatable {
    enum Verdict: String, Codable { case keep, test, study }

    var label: String
    var verdict: Verdict
    /// The value Baysyl would try, as text ("50 %"). nil for keep and study.
    var to: String?
    /// 0 to 100, or nil.
    var percent: Int?
    var why: String
}

enum BaysylSettingTakes {
    static let maxTakes = 120
    static let labelLimit = 80
    static let toLimit = 24
    static let whyLimit = 180

    /// Defensive decode of the brief's optional `takes` array. A row needs a label, a known verdict and a reason.
    /// Anything else is skipped. No usable row is the same as no array. Never throws.
    static func decode(_ value: Any?) -> [BaysylSettingTake]? {
        var takes: [BaysylSettingTake] = []
        for case let raw as [String: Any] in (value as? [Any]) ?? [] {
            guard takes.count < maxTakes else { break }
            guard let label = BaysylBriefDecoder.string(raw["label"], limit: labelLimit),
                  let verdictText = BaysylBriefDecoder.string(raw["verdict"], limit: 8),
                  let verdict = BaysylSettingTake.Verdict(rawValue: verdictText),
                  let why = BaysylBriefDecoder.string(raw["why"], limit: whyLimit)
            else { continue }
            takes.append(
                BaysylSettingTake(
                    label: label,
                    verdict: verdict,
                    to: verdict == .test ? BaysylBriefDecoder.string(raw["to"], limit: toLimit) : nil,
                    percent: BaysylBriefDecoder.percent(raw["percent"]),
                    why: why
                )
            )
        }
        return takes.isEmpty ? nil : takes
    }

    /// Labels are matched without case and outer spaces. First match wins.
    static func key(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func take(for label: String, in takes: [BaysylSettingTake]?) -> BaysylSettingTake? {
        guard let takes, !takes.isEmpty else { return nil }
        let wanted = key(label)
        return takes.first { key($0.label) == wanted }
    }

    /// The first line of the row: "Baysyl: try 50 % · 60% sure", "Baysyl: keep · 70% sure", "Baysyl: studying".
    static func headline(_ take: BaysylSettingTake) -> String {
        var text: String
        switch take.verdict {
        case .keep: text = "Baysyl: keep as it is"
        case .study: text = "Baysyl: studying this one"
        case .test: text = take.to.map { "Baysyl: try \($0)" } ?? "Baysyl: worth a test"
        }
        if let percent = take.percent { text += " · \(percent)% sure" }
        return text
    }
}

/// The row under a setting. Shows nothing when the add-ons are off, in safe mode, or when there is no take.
struct BaysylSettingTakeRow: View {
    let take: BaysylSettingTake?

    init(label: String) {
        if BaysylAddOns.settingsSuggestions {
            take = BaysylSettingTakes.take(for: label, in: BaysylBriefStore.shared.displayBrief?.takes)
        } else {
            take = nil
        }
    }

    var body: some View {
        if let take {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: BaysylSettingTakes.headline(take))
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(take.verdict == .test ? .orange : .secondary)
                Text(verbatim: take.why)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .accessibilityElement(children: .combine)
        }
    }
}
