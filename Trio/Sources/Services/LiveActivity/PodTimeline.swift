import Foundation

// Shared by the app target and the widget extension (LiveActivityExtension). Foundation only.
// Display only: read-only arithmetic on a time the app already has. Nothing here talks to the pump.

/// Where an Omnipod's life falls on a chart's time axis.
///
/// The one input is the pod's expiry (`PodState.expiresAt`, 72 hours after activation, which the app
/// already shows in the Home header). From it: when the pod was put on (72 hours earlier) and when it
/// stops delivering (8 hours later). A marker is produced only when its time is inside the window.
enum PodTimeline {
    /// Nominal pod life, activation to the expiry advisory.
    static let lifetime: TimeInterval = 72 * 3600
    /// The pod keeps delivering this long after expiry, then stops.
    static let grace: TimeInterval = 8 * 3600
    /// The countdown chip is shown from this long before expiry.
    static let chipLead: TimeInterval = 2 * 3600

    enum Kind: Equatable {
        /// The pod was put on.
        case changed
        /// 72 hours: change it.
        case expires
        /// 80 hours: delivery stops.
        case ends

        var label: String {
            switch self {
            case .changed: return "POD CHANGED"
            case .expires: return "POD 72 h"
            case .ends: return "POD ENDS"
            }
        }
    }

    struct Marker: Equatable {
        let kind: Kind
        let date: Date
        /// 0 at the window's start, 1 at its end.
        let fraction: Double
    }

    /// The markers inside `windowStart ... windowEnd`, in time order. Empty when there is no expiry
    /// (no pod, or a pump that is not an Omnipod) or the window is empty.
    static func markers(expiresAt: Date?, windowStart: Date, windowEnd: Date) -> [Marker] {
        guard let expiresAt else { return [] }
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        let all: [(Kind, Date)] = [
            (.changed, expiresAt.addingTimeInterval(-lifetime)),
            (.expires, expiresAt),
            (.ends, expiresAt.addingTimeInterval(grace))
        ]
        return all.compactMap { kind, date in
            guard date >= windowStart, date <= windowEnd else { return nil }
            return Marker(kind: kind, date: date, fraction: date.timeIntervalSince(windowStart) / span)
        }
    }

    enum Chip: Equatable {
        /// Under two hours to the 72-hour mark, at this time.
        case expires(Date)
        /// Past 72 hours; delivery stops at this time.
        case ends(Date)
    }

    /// The small reminder for charts with little or no future on them: nothing until two hours before
    /// expiry, then the expiry time, then (past expiry) the time delivery stops, then nothing again.
    static func chip(expiresAt: Date?, now: Date) -> Chip? {
        guard let expiresAt else { return nil }
        let remaining = expiresAt.timeIntervalSince(now)
        if remaining > chipLead { return nil }
        if remaining > 0 { return .expires(expiresAt) }
        if remaining > -grace { return .ends(expiresAt.addingTimeInterval(grace)) }
        return nil
    }
}
