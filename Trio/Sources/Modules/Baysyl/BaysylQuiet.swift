import Combine
import Foundation
import UserNotifications

// "Baysyl quiet": tells the user when the Mac that writes the Baysyl brief has stopped checking in.
//
// Display and one local notification only. It reads two dates the brief reader already stored; it reads no
// file, makes no network call and asks for no permission. Nothing here is read by the algorithm, the pump, the
// CGM or any dosing code, and Trio's own alarms are untouched.

// MARK: - Rules (pure)

enum BaysylQuiet {
    /// A brief older than this when it was read means the Mac has gone quiet.
    static let threshold: TimeInterval = 60 * 60
    /// No notification from 11 pm up to 6 am local time; one that falls due then waits for 6 am.
    static let nightStartHour = 23
    static let nightEndHour = 6

    static let notificationIdentifier = "bryan.baysyl.quiet"
    static let notificationTitle = "Baysyl is quiet"

    /// The Mac's last check-in, when the phone KNOWS Baysyl has gone quiet; nil otherwise.
    ///
    /// The age is measured at the moment of the last good read (`readAt`), not against the clock: the phone
    /// only reads the brief while Trio is open, so "an hour since the brief I hold was written" would be true
    /// every time the phone sat locked for an hour with the Mac running fine. A brief that was already over
    /// an hour old when the phone read it is the evidence. A brief never read, or one with no time, is a
    /// setup state: nil.
    static func quietSince(checkIn: Date?, readAt: Date?) -> Date? {
        guard let checkIn, let readAt else { return nil }
        return readAt.timeIntervalSince(checkIn) > threshold ? checkIn : nil
    }

    static func isNight(_ now: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour >= nightStartHour || hour < nightEndHour
    }

    /// Whole minutes since the check-in; nil without one, 0 for a check-in in the future (clock difference).
    static func ageMinutes(checkIn: Date?, now: Date) -> Int? {
        guard let checkIn else { return nil }
        let seconds = now.timeIntervalSince(checkIn)
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(min(seconds / 60, 10_000_000))
    }

    /// "5:53 am" for today, "Sat 5:53 am" within the last week, "Nov 21, 5:53 am" before that.
    static func timeText(
        _ since: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        // "5:53 AM" (with a narrow no-break space on current systems) becomes "5:53 am".
        let time = formatter.string(from: since)
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .lowercased(with: locale)
        if calendar.isDate(since, inSameDayAs: now) { return time }
        let days = now.timeIntervalSince(since) / 86400
        formatter.setLocalizedDateFormatFromTemplate(days >= 0 && days < 6 ? "EEE" : "MMMd")
        let day = formatter.string(from: since)
        return days >= 0 && days < 6 ? "\(day) \(time)" : "\(day), \(time)"
    }

    static func line(
        since: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        "Baysyl quiet since \(timeText(since, now: now, calendar: calendar, locale: locale))"
    }

    static func notificationBody(
        since: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        "No check-in from the Mac since \(timeText(since, now: now, calendar: calendar, locale: locale)). "
            + "Trio and your Dexcom alarms are not affected."
    }
}

/// The once-per-quiet-spell rule. A spell is named by the check-in time it started from: a later check-in
/// followed by silence is a new spell, and a fresh brief ends the spell.
struct BaysylQuietSpell: Equatable {
    enum Action: Equatable {
        case none
        /// Send the one notification for the spell that began at this check-in.
        case notify(since: Date)
        /// A fresh brief arrived after a notification was sent: take that notification away.
        case withdraw
    }

    /// The check-in time of the spell a notification was already sent for.
    var notifiedFor: Date?

    /// - Parameters:
    ///   - noticeOn: the switch is on, the brief is on (so not safe mode) and a folder is chosen.
    ///   - hasRead: a brief with a time has been read at least once.
    ///   - quietSince: `BaysylQuiet.quietSince(checkIn:readAt:)`.
    mutating func step(
        noticeOn: Bool,
        hasRead: Bool,
        quietSince: Date?,
        now: Date,
        calendar: Calendar
    ) -> Action {
        // Nothing read yet is a setup state, not an outage.
        guard hasRead else { return .none }
        guard let quietSince else {
            // A fresh brief: the spell is over, whatever the switch says now.
            guard notifiedFor != nil else { return .none }
            notifiedFor = nil
            return .withdraw
        }
        guard noticeOn, notifiedFor != quietSince else { return .none }
        // Held through the night; the first check at or after 6 am sends it if this is still the state.
        guard !BaysylQuiet.isNight(now, calendar: calendar) else { return .none }
        notifiedFor = quietSince
        return .notify(since: quietSince)
    }
}

// MARK: - Service

/// Runs the rule after every brief read attempt and on every new glucose reading (which is what wakes Trio
/// in the background), and sends or withdraws the one notification. Everything happens on its own utility
/// queue; each entry point returns at once.
final class BaysylQuietService: @unchecked Sendable {
    static let shared = BaysylQuietService(store: .shared)

    private let store: BaysylBriefStore
    private let queue = DispatchQueue(label: "bryan.baysyl.quiet", qos: .utility)
    private var started = false
    private var subscription: AnyCancellable?
    private var delivering = false

    init(store: BaysylBriefStore) {
        self.store = store
    }

    /// Subscribes to new glucose readings, once, and only while "Tell me when Baysyl goes quiet" is on (so
    /// never in safe mode), the launch has finished and the services exist. Called when the launch finishes
    /// and when a switch is turned on.
    func startIfNeeded() {
        let launchGuard = BaysylLaunchGuard.shared
        guard !BaysylLaunchGuard.isRunningTests, BaysylAddOns.quietNotice,
              launchGuard.isFinished, launchGuard.areServicesReady else { return }
        queue.async { [weak self] in
            guard let self, !self.started,
                  let glucoseStorage = TrioApp.resolver.resolve(GlucoseStorage.self) else { return }
            self.started = true
            self.subscription = glucoseStorage.updatePublisher
                .receive(on: self.queue)
                .sink { [weak self] _ in self?.evaluate(now: Date()) }
            self.evaluate(now: Date())
        }
    }

    /// One check, from already stored data. Called by the brief reader after each read attempt.
    func check() {
        guard !BaysylLaunchGuard.isRunningTests else { return }
        queue.async { [weak self] in self?.evaluate(now: Date()) }
    }

    // On `queue`.
    private func evaluate(now: Date) {
        guard !delivering else { return }
        var spell = BaysylQuietSpell(notifiedFor: store.quietNotifiedFor)
        let action = spell.step(
            noticeOn: BaysylAddOns.quietNotice && store.hasFolder,
            hasRead: store.lastGoodCheckIn != nil && store.lastGoodReadAt != nil,
            quietSince: store.quietSince,
            now: now,
            calendar: .current
        )
        switch action {
        case .none:
            break
        case .withdraw:
            store.quietNotifiedFor = nil
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [BaysylQuiet.notificationIdentifier])
            center.removeDeliveredNotifications(withIdentifiers: [BaysylQuiet.notificationIdentifier])
        case let .notify(since):
            // Marked as sent only once iOS has accepted it; a refusal is tried again on the next check.
            delivering = true
            Self.deliver(since: since, now: now) { [weak self] accepted in
                self?.queue.async {
                    guard let self else { return }
                    self.delivering = false
                    if accepted { self.store.quietNotifiedFor = since }
                }
            }
        }
    }

    /// An ordinary notification through the permission the app already has. Never asks for permission; when
    /// notifications are not allowed, nothing is sent.
    private static func deliver(since: Date, now: Date, completion: @escaping (Bool) -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized,
                 .ephemeral,
                 .provisional:
                break
            default:
                completion(false)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = BaysylQuiet.notificationTitle
            content.body = BaysylQuiet.notificationBody(since: since, now: now)
            // The ordinary level and the ordinary sound: silent mode and Focus apply as for any app.
            content.interruptionLevel = .active
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: BaysylQuiet.notificationIdentifier,
                content: content,
                trigger: nil
            )
            center.add(request) { error in completion(error == nil) }
        }
    }
}
