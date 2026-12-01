import Foundation
import Network

/// Sets a shared clock by asking an internet time server (SNTP), so two phones far apart
/// can agree on "when" to within a few hundredths of a second.
///
/// Shared time = `Clock.continuous() + offset`. The offset is taken from the quickest of several
/// round trips, because a quick round trip leaves the least room for error; half that round trip
/// is the honest error bound.
enum TimeSync {
    struct Result {
        /// Add to `Clock.continuous()` to get shared (true Unix) time.
        let offset: Double
        /// Worst-case error of `offset`, in seconds.
        let uncertainty: Double
    }

    static let servers = ["time.apple.com", "time.google.com"]

    static func measure(samples: Int = 8) async -> Result? {
        var best: (offset: Double, rtt: Double)?
        for server in servers {
            for _ in 0..<samples {
                if let s = await sample(host: server), best == nil || s.rtt < best!.rtt {
                    best = s
                }
            }
            if best != nil { break }
        }
        guard let best else { return nil }
        return Result(offset: best.offset, uncertainty: max(0.001, best.rtt / 2))
    }

    private final class Once<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        init(_ c: CheckedContinuation<T, Never>) { continuation = c }
        func resume(_ value: T) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(returning: value)
        }
    }

    private final class Stamp: @unchecked Sendable { var sent = 0.0 }

    /// One SNTP round trip: (offset, round-trip time), or nil after 2 s.
    static func sample(host: String) async -> (offset: Double, rtt: Double)? {
        await withCheckedContinuation { continuation in
            let once = Once<(offset: Double, rtt: Double)?>(continuation)
            let stamp = Stamp()
            let connection = NWConnection(host: NWEndpoint.Host(host), port: 123, using: .udp)
            let queue = DispatchQueue(label: "DockTimer.sntp")
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var packet = [UInt8](repeating: 0, count: 48)
                    packet[0] = 0x1B // version 3, client mode
                    stamp.sent = Clock.continuous()
                    connection.send(content: Data(packet), completion: .contentProcessed { _ in })
                    connection.receiveMessage { data, _, _, _ in
                        let received = Clock.continuous()
                        defer { connection.cancel() }
                        guard let data, data.count >= 48 else { return once.resume(nil) }
                        let serverReceived = ntpTime(data, at: 32)
                        let serverSent = ntpTime(data, at: 40)
                        guard serverSent > 0 else { return once.resume(nil) }
                        let offset = ((serverReceived - stamp.sent) + (serverSent - received)) / 2
                        let rtt = (received - stamp.sent) - (serverSent - serverReceived)
                        once.resume((offset, max(0, rtt)))
                    }
                case .failed, .cancelled:
                    once.resume(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2) {
                once.resume(nil)
                connection.cancel()
            }
        }
    }

    /// NTP timestamp (seconds since 1900, 32.32 fixed point) as Unix seconds.
    private static func ntpTime(_ data: Data, at index: Int) -> Double {
        let bytes = [UInt8](data)
        func word(_ i: Int) -> UInt32 {
            UInt32(bytes[i]) << 24 | UInt32(bytes[i + 1]) << 16 | UInt32(bytes[i + 2]) << 8 | UInt32(bytes[i + 3])
        }
        let seconds = word(index), fraction = word(index + 4)
        guard seconds != 0 else { return 0 }
        return Double(seconds) - 2_208_988_800 + Double(fraction) / 4_294_967_296
    }
}
