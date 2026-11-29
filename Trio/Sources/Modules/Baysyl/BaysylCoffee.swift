import SwiftUI
import UIKit

// The "Coffee" button: one tap queues an inert Nightscout Note ("Coffee: with cream") in the note outbox.
//
// Reporting only. Nothing here creates a carb, fat or protein entry, a bolus, a temp target or an override,
// and nothing here is read by the algorithm. The only thing that leaves the phone is a Note (text and time)
// through the existing Note upload to the user's own Nightscout.

// MARK: - Rules (pure)

enum BaysylCoffee {
    /// The whole Note. Fixed text: nothing typed, measured or personal is ever added to it.
    static let noteText = "Coffee: with cream"
    /// A second tap inside this many seconds is ignored (double-tap guard).
    static let repeatGuard: TimeInterval = 60
    /// How long the confirmation line stays under the buttons.
    static let messageDuration: TimeInterval = 4

    enum TapResult: Equatable {
        /// A Note was queued for this time.
        case logged(Date)
        /// Nothing was queued: a coffee was already logged at this time, less than `repeatGuard` ago.
        case alreadyLogged(Date)
    }

    /// What a tap at `now` does, given when the last coffee was logged. A last time in the future (the clock
    /// was set back) does not block.
    static func decide(now: Date, lastLogged: Date?) -> TapResult {
        if let lastLogged {
            let elapsed = now.timeIntervalSince(lastLogged)
            if elapsed >= 0, elapsed < repeatGuard { return .alreadyLogged(lastLogged) }
        }
        return .logged(now)
    }

    /// "2:14 pm".
    static func timeText(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date).lowercased()
    }

    /// "Coffee logged 2:14 pm" / "Coffee already logged 2:14 pm".
    static func message(for result: TapResult, timeZone: TimeZone = .current) -> String {
        switch result {
        case let .logged(date): return "Coffee logged \(timeText(date, timeZone: timeZone))"
        case let .alreadyLogged(date): return "Coffee already logged \(timeText(date, timeZone: timeZone))"
        }
    }

    /// The button is shown: the switch is on (a missing value means on) and safe mode is off.
    static func isButtonOn(defaults: UserDefaults, safeMode: Bool) -> Bool {
        BaysylAddOns.isOn(key: BaysylAddOns.coffeeButtonKey, defaults: defaults, safeMode: safeMode)
    }
}

// MARK: - Log

/// Remembers when the last coffee was logged (so the double-tap guard outlives the screen) and queues the Note.
final class BaysylCoffeeLog {
    /// State, not a setting: the time of the last logged coffee.
    static let lastLoggedKey = "bryan.coffee.lastLoggedAt"

    static let shared = BaysylCoffeeLog(defaults: .standard, outbox: .shared)

    private let defaults: UserDefaults
    private let outbox: BaysylNoteOutbox
    private let lock = NSLock()

    init(defaults: UserDefaults, outbox: BaysylNoteOutbox) {
        self.defaults = defaults
        self.outbox = outbox
    }

    var lastLogged: Date? {
        defaults.object(forKey: Self.lastLoggedKey) as? Date
    }

    /// One tap. Queues the Note unless one was queued less than `BaysylCoffee.repeatGuard` ago.
    /// Does not upload: the caller asks the outbox to flush.
    @discardableResult func tap(now: Date = Date()) -> BaysylCoffee.TapResult {
        lock.lock()
        defer { lock.unlock() }
        let result = BaysylCoffee.decide(now: now, lastLogged: lastLogged)
        if case let .logged(date) = result {
            outbox.enqueue(BaysylCoffee.noteText, at: date)
            defaults.set(date, forKey: Self.lastLoggedKey)
        }
        return result
    }
}

// MARK: - The one tap action (shared by every Coffee button)

extension BaysylCoffeeLog {
    /// What every Coffee button does when tapped: the guarded tap on the shared log, the haptic, and (when a
    /// Note was queued) a flush of the outbox. Returns the confirmation line to show.
    @MainActor static func buttonTapped() -> String {
        let result = shared.tap()
        switch result {
        case .logged:
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            BaysylStartup.flushOutbox()
        case .alreadyLogged:
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        return BaysylCoffee.message(for: result)
    }
}

// MARK: - Button

/// The cup button, drawn to sit in the row of one-tap meal preset buttons. It reports what happened through
/// `message`; the row shows that line and clears it.
struct BaysylCoffeeButton: View {
    @Binding var message: String?

    static let title = "Coffee"
    static let symbol = "cup.and.saucer.fill"

    private enum Config {
        static let iconSize: CGFloat = 44
        static let buttonWidth: CGFloat = 64
    }

    var body: some View {
        Button {
            message = BaysylCoffeeLog.buttonTapped()
        } label: {
            VStack(spacing: 4) {
                icon
                Text(verbatim: Self.title)
                    .font(.caption2)
                    .offworldChipText()
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }
            .frame(width: Config.buttonWidth)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "Log coffee with cream"))
        .accessibilityValue(Text(verbatim: message ?? ""))
    }

    @ViewBuilder private var icon: some View {
        let themed = OffworldTheme.isEnabled
        let lit = message != nil
        ZStack {
            if themed {
                Circle().fill(OffworldTheme.Swatch.panelRaised.color)
                Circle().strokeBorder(
                    (lit ? OffworldTheme.Swatch.gold : OffworldTheme.Swatch.brass).color,
                    lineWidth: lit ? 1.5 : 1
                )
                Image(systemName: Self.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(OffworldTheme.Swatch.gold.color)
                    .offworldGlow(OffworldTheme.Swatch.gold.color)
            } else {
                Circle().fill(Color.brown.opacity(lit ? 0.3 : 0.15))
                if lit {
                    Circle().strokeBorder(Color.brown, lineWidth: 1.5)
                }
                Image(systemName: Self.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.brown)
            }
        }
        .frame(width: Config.iconSize, height: Config.iconSize)
    }
}

// MARK: - Home screen chip

/// The one-tap Coffee control on Home: a 32 pt round chip, the same size and rim as the alarm bell it sits
/// beside in the IOB / COB row. Same action as `BaysylCoffeeButton` (`BaysylCoffeeLog.buttonTapped`).
struct BaysylCoffeeHomeChip: View {
    @Binding var message: String?

    static let accessibilityLabel = "Log coffee"
    static let size: CGFloat = 32

    var body: some View {
        let themed = OffworldTheme.isEnabled
        let lit = message != nil
        Button {
            let line = BaysylCoffeeLog.buttonTapped()
            message = line
            UIAccessibility.post(notification: .announcement, argument: line)
        } label: {
            Group {
                if themed {
                    Image(systemName: BaysylCoffeeButton.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OffworldTheme.Swatch.gold.color)
                        .offworldGlow(OffworldTheme.Swatch.gold.color)
                        .frame(width: Self.size, height: Self.size)
                        .overlay(
                            Circle().stroke(
                                (lit ? OffworldTheme.Swatch.gold : OffworldTheme.Swatch.brass).color,
                                lineWidth: 1.5
                            )
                        )
                } else {
                    Image(systemName: BaysylCoffeeButton.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: Self.size, height: Self.size)
                        .overlay(Circle().stroke(Color.primary.opacity(lit ? 0.9 : 0.4), lineWidth: 2))
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel))
        .accessibilityValue(Text(verbatim: message ?? ""))
        .accessibilityAddTraits(.isButton)
    }
}

/// The confirmation line on Home, drawn as an overlay so nothing moves. Not a control: taps pass through.
struct BaysylCoffeeToast: View {
    let message: String?

    var body: some View {
        ZStack {
            if let message {
                let themed = OffworldTheme.isEnabled
                Text(verbatim: message)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(themed ? AnyShapeStyle(OffworldTheme.Swatch.gold.color) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background {
                        if themed {
                            Capsule().fill(OffworldTheme.Swatch.panelRaised.color)
                        } else {
                            Capsule().fill(.regularMaterial)
                        }
                    }
                    .overlay(
                        Capsule().stroke(
                            themed ? OffworldTheme.Swatch.brass.color : Color.primary.opacity(0.25),
                            lineWidth: 1
                        )
                    )
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: message)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Clears a Coffee confirmation line after `BaysylCoffee.messageDuration`; a new tap restarts the wait.
    func baysylCoffeeMessageExpiry(_ message: Binding<String?>) -> some View {
        task(id: message.wrappedValue) {
            guard message.wrappedValue != nil else { return }
            try? await Task.sleep(nanoseconds: UInt64(BaysylCoffee.messageDuration * 1_000_000_000))
            if !Task.isCancelled { message.wrappedValue = nil }
        }
    }
}
