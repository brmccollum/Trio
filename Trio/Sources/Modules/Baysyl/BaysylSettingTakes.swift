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

    /// Takes for one schedule's blocks: rows whose label is "<kind>@<HH:mm>" ("basal@10:00"), in file order.
    static func blocks(for kind: String, in takes: [BaysylSettingTake]?) -> [BaysylSettingTake] {
        let prefix = kind.lowercased() + "@"
        return (takes ?? []).filter { key($0.label).hasPrefix(prefix) }
    }

    /// "basal@10:00" -> "10:00". Empty when the label has no "@".
    static func blockStart(_ take: BaysylSettingTake) -> String {
        guard let at = take.label.firstIndex(of: "@") else { return "" }
        return String(take.label[take.label.index(after: at)...]).trimmingCharacters(in: .whitespaces)
    }

    /// One block's line: "10:00  try 0.90 · 65% sure", "08:00  keep · 70% sure", "16:00  studying".
    static func blockHeadline(_ take: BaysylSettingTake) -> String {
        var text = blockStart(take) + "  "
        switch take.verdict {
        case .keep: text += "keep"
        case .study: text += "studying"
        case .test: text += take.to.map { "try \($0)" } ?? "worth a test"
        }
        if let percent = take.percent { text += " · \(percent)% sure" }
        return text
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

/// "Baysyl recommends" on a schedule editor (Basal Rates, ISF, Carb Ratio): one line per block, text only.
/// Bryan, Dec 25 2026, of the Basal Rates page: "This is the page I would expect my recs to go."
/// The editor's bar does not scroll, so only the blocks Baysyl would change show at first; "Show every block"
/// opens the rest in a list of limited height.
struct BaysylScheduleTakesList: View {
    let takes: [BaysylSettingTake]
    @State private var showAll = false

    static let title = "Baysyl recommends"
    static let noChange = "No change to this schedule right now."

    private var changes: [BaysylSettingTake] { takes.filter { $0.verdict == .test } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: Self.title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Button {
                    showAll.toggle()
                } label: {
                    Text(verbatim: showAll ? "Show changes only" : "Show every block (\(takes.count))")
                        .font(.footnote)
                }
            }
            if showAll {
                ScrollView {
                    rows(takes)
                }
                .frame(maxHeight: 220)
            } else if changes.isEmpty {
                Text(verbatim: Self.noChange)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                rows(changes)
            }
        }
        .padding(.top, 8)
    }

    private func rows(_ list: [BaysylSettingTake]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, take in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: BaysylSettingTakes.blockHeadline(take))
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(take.verdict == .test ? .orange : .primary)
                    Text(verbatim: take.why)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
