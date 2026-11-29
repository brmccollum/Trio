import SwiftUI

/// The Baysyl brief as the watch received it: one short "now" line, the tests to run and the Mac's job rows.
/// Display only; every string was written and capped by the phone.
struct WatchBaysylBrief: Equatable {
    struct Test: Equatable {
        var tag: String
        var action: String
    }

    struct Job: Equatable {
        var tag: String
        var last: String
        var ok: Bool
    }

    static let maxTests = 5
    static let maxJobs = 6

    var now: String?
    var tests: [Test]
    var jobs: [Job]
    var updated: Date?
    /// The Mac's last check-in, sent only while the phone knows Baysyl has gone quiet.
    var quietSince: Date?

    /// nil for an empty or unusable dictionary (the phone sends an empty one for "no brief").
    init?(dictionary: [String: Any]) {
        let rawTests = dictionary[WatchMessageKeys.baysylBriefTests] as? [[String: Any]] ?? []
        tests = rawTests.prefix(Self.maxTests).compactMap { raw in
            guard let action = raw[WatchMessageKeys.baysylBriefTestDo] as? String, !action.isEmpty else { return nil }
            return Test(tag: raw[WatchMessageKeys.baysylBriefTestTag] as? String ?? "", action: action)
        }
        let rawJobs = dictionary[WatchMessageKeys.baysylBriefJobs] as? [[String: Any]] ?? []
        jobs = rawJobs.prefix(Self.maxJobs).compactMap { raw in
            guard let tag = raw[WatchMessageKeys.baysylBriefJobTag] as? String, !tag.isEmpty,
                  let ok = raw[WatchMessageKeys.baysylBriefJobOK] as? Bool
            else { return nil }
            return Job(tag: tag, last: raw[WatchMessageKeys.baysylBriefJobLast] as? String ?? "", ok: ok)
        }
        if let text = dictionary[WatchMessageKeys.baysylBriefNow] as? String, !text.isEmpty { now = text }
        guard now != nil || !tests.isEmpty || !jobs.isEmpty else { return nil }
        updated = (dictionary[WatchMessageKeys.baysylBriefUpdated] as? TimeInterval)
            .map { Date(timeIntervalSince1970: $0) }
        quietSince = (dictionary[WatchMessageKeys.baysylBriefQuietSince] as? TimeInterval)
            .map { Date(timeIntervalSince1970: $0) }
    }
}

/// Page 4 of the main watch view: the tests to run, readable at a glance.
///
/// Every test is its own card of the same weight (tag chip, its place in the list, and what to do in up to
/// two lines). Under them: the short "now" line, the SYSTEMS card (the Mac's scheduled jobs and whether each
/// ran on time) and when the brief was written. The content is kept inside the page's safe area, which ends
/// above the three buttons, so nothing is read through them. Display only. Nothing on this page sends a request to the phone.
struct BaysylBriefWatchView: View {
    let brief: WatchBaysylBrief?
    /// Optional Off-world appearance, same flag the other watch views follow.
    let offworldTheme: Bool
    /// Off-world only: true while this page is the one showing and nothing covers it (moving decoration).
    var motion: Bool = false
    /// Off-world only: changes when the glitch reveal should play.
    var glitchTick: Int = 0

    static let emptyMessage = "No brief yet"
    static let systemsTitle = "Systems"
    static let okMark = "OK"
    static let lateMark = "LATE"
    /// A little room after the last line, so it does not sit right on the fade.
    static let endSpacer: CGFloat = 10

    /// "updated 9:20 AM", with the weekday in front when the brief is not from today.
    static func updatedLine(_ updated: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = updated.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(updated, inSameDayAs: now) { return "updated \(time)" }
        return "updated \(updated.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    /// "Baysyl quiet since 5:53 am", with the weekday in front when that was not today.
    static func quietLine(_ since: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = since.formatted(date: .omitted, time: .shortened)
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .lowercased()
        if calendar.isDate(since, inSameDayAs: now) { return "Baysyl quiet since \(time)" }
        return "Baysyl quiet since \(since.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    private var labelColor: Color { offworldTheme ? WatchOffworldTheme.muted : Color.secondary }
    private var textColor: Color { offworldTheme ? WatchOffworldTheme.ink : Color.white }

    private static let endID = "baysyl-end"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 5) {
                    if let brief {
                        content(brief)
                    } else {
                        Text(verbatim: Self.emptyMessage)
                            .font(.footnote)
                            .foregroundStyle(labelColor)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .watchOffworldCard(active: offworldTheme, cornerRadius: 12, horizontal: 8, vertical: 10)
                            .padding(.top, 10)
                    }
                    Color.clear
                        .frame(height: Self.endSpacer)
                        .id(Self.endID)
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
            }
            // The page's safe area already ends above the three buttons (and below the IOB/COB row), but a
            // scroll view draws its content past its own frame, which is how rows used to show through the
            // buttons. The mask keeps the content inside the frame, fading over the last few points.
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.93),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            #if DEBUG && targetEnvironment(simulator)
                // Screenshot aid, simulator debug builds only: `-BaysylScrollEnd 1` shows the end of the page.
                .onAppear {
                    guard ProcessInfo.processInfo.arguments.contains("-BaysylScrollEnd") else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { proxy.scrollTo(Self.endID, anchor: .bottom) }
                }
            #endif
        }
    }

    @ViewBuilder private func content(_ brief: WatchBaysylBrief) -> some View {
        // Only while the phone knows the Mac has stopped checking in: one small calm line, first on the page.
        if let quietSince = brief.quietSince {
            Text(verbatim: Self.quietLine(quietSince))
                .font(.caption2)
                .foregroundStyle(labelColor)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: offworldTheme ? .center : .leading)
        }
        // Every test: one card, all the same weight.
        ForEach(Array(brief.tests.enumerated()), id: \.offset) { index, test in
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    chip(test.tag)
                    Spacer(minLength: 0)
                    Text(verbatim: "\(index + 1)/\(brief.tests.count)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(labelColor)
                }
                if index == 0 {
                    instruction(test.action)
                        .watchOffworldGlitch(trigger: glitchTick, active: offworldTheme, onScreen: motion)
                } else {
                    instruction(test.action)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .watchOffworldCard(active: offworldTheme, cornerRadius: 10, horizontal: 7, vertical: 5)
            .overlay(alignment: .top) {
                // Off-world: a short light runs along the top edge of the first card.
                if offworldTheme, index == 0 {
                    WatchOffworldSweep(onScreen: motion)
                        .frame(height: 2)
                        .padding(.horizontal, 10)
                }
            }
            .accessibilityElement(children: .combine)
            if !offworldTheme { rule }
        }

        // The "now" line: a slim strip with a gold bar at its leading edge.
        if let now = brief.now {
            HStack(alignment: .top, spacing: 6) {
                if offworldTheme {
                    Capsule().fill(WatchOffworldTheme.gold).frame(width: 2)
                }
                Text(verbatim: now)
                    .font(.caption2)
                    .foregroundStyle(textColor)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .watchOffworldCard(active: offworldTheme, cornerRadius: 8, horizontal: 7, vertical: 4)
        }

        if !brief.jobs.isEmpty {
            if !offworldTheme { rule }
            systems(brief.jobs)
        }

        if let updated = brief.updated {
            if !offworldTheme { rule }
            Text(verbatim: Self.updatedLine(updated))
                .font(.caption2)
                .foregroundStyle(labelColor)
                .watchOffworldDigits(active: offworldTheme)
                .frame(maxWidth: .infinity, alignment: offworldTheme ? .center : .leading)
                .padding(.top, offworldTheme ? 2 : 0)
        }
    }

    private func instruction(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(textColor)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The Mac's scheduled jobs: name, when each last ran, and OK or LATE.
    private func systems(_ jobs: [WatchBaysylBrief.Job]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: Self.systemsTitle)
                .font(offworldTheme ? WatchOffworldTheme.heading(10) : .caption2)
                .textCase(.uppercase)
                .foregroundStyle(offworldTheme ? WatchOffworldTheme.gold : Color.secondary)
            ForEach(Array(jobs.enumerated()), id: \.offset) { _, job in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: job.tag)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(textColor)
                    Spacer(minLength: 2)
                    Text(verbatim: job.last)
                        .font(.system(size: 11))
                        .foregroundStyle(labelColor)
                    Text(verbatim: job.ok ? Self.okMark : Self.lateMark)
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(
                            job.ok
                                ? (offworldTheme ? WatchOffworldTheme.mint : Color.green)
                                : (offworldTheme ? WatchOffworldTheme.amber : Color.orange)
                        )
                        .frame(minWidth: 28, alignment: .trailing)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .watchOffworldCard(active: offworldTheme, cornerRadius: 10, horizontal: 7, vertical: 5)
    }

    /// The tag: dark wide-face letters on a gold plate with the theme on, a plain filled capsule without it.
    @ViewBuilder private func chip(_ tag: String) -> some View {
        if !tag.isEmpty {
            let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
            Text(verbatim: tag)
                .font(
                    offworldTheme
                        ? WatchOffworldTheme.heading(11)
                        : Font.system(size: 11, weight: .heavy, design: .rounded)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(offworldTheme ? WatchOffworldTheme.background : Color.black)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    shape.fill(
                        offworldTheme ? AnyShapeStyle(WatchOffworldTheme.plusFill) : AnyShapeStyle(Color.white.opacity(0.85))
                    )
                )
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var rule: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.4))
            .frame(height: 1)
    }
}

#if DEBUG
    extension WatchBaysylBrief {
        /// Made-up content for previews and simulator screenshots.
        static let sample = WatchBaysylBrief(dictionary: [
            WatchMessageKeys.baysylBriefNow: "Sample: pod hour 60 at 11:42 am",
            WatchMessageKeys.baysylBriefTests: [
                [
                    WatchMessageKeys.baysylBriefTestTag: "RUN",
                    WatchMessageKeys.baysylBriefTestDo: "Temp target 150 before the mile"
                ],
                [WatchMessageKeys.baysylBriefTestTag: "SLUDGE", WatchMessageKeys.baysylBriefTestDo: "No bolus, 60%"],
                [WatchMessageKeys.baysylBriefTestTag: "BASAL", WatchMessageKeys.baysylBriefTestDo: "Skip food 2 to 6 pm"],
                [WatchMessageKeys.baysylBriefTestTag: "LATE", WatchMessageKeys.baysylBriefTestDo: "Log food after midnight"],
                [WatchMessageKeys.baysylBriefTestTag: "POD", WatchMessageKeys.baysylBriefTestDo: "Change on day 3 morning"]
            ],
            WatchMessageKeys.baysylBriefJobs: [
                [
                    WatchMessageKeys.baysylBriefJobTag: "5 MIN",
                    WatchMessageKeys.baysylBriefJobLast: "running",
                    WatchMessageKeys.baysylBriefJobOK: true
                ],
                [
                    WatchMessageKeys.baysylBriefJobTag: "MONITOR",
                    WatchMessageKeys.baysylBriefJobLast: "8:40 pm",
                    WatchMessageKeys.baysylBriefJobOK: true
                ],
                [
                    WatchMessageKeys.baysylBriefJobTag: "DEEP",
                    WatchMessageKeys.baysylBriefJobLast: "9:49 am",
                    WatchMessageKeys.baysylBriefJobOK: false
                ],
                [
                    WatchMessageKeys.baysylBriefJobTag: "REVIEW",
                    WatchMessageKeys.baysylBriefJobLast: "6:20 am",
                    WatchMessageKeys.baysylBriefJobOK: true
                ]
            ],
            WatchMessageKeys.baysylBriefUpdated: 1_795_875_600.0
        ])
    }

    #Preview {
        BaysylBriefWatchView(brief: WatchBaysylBrief.sample, offworldTheme: true)
    }
#endif
