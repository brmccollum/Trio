import Foundation
import Network
import SwiftUI

/// Labs: sends race videos (and each race's results file) to a paired Mac on the same Wi-Fi.
///
/// Pairing is a link the Mac shows as a QR code (`docktimer://pair?...`); scanning it with the iPhone
/// camera hands this app the secret both ends use (see `MacLinkWire`). Sending starts by itself whenever
/// the app is open and the Mac is found; the Mac says which videos it already has.
@MainActor
final class MacSender: ObservableObject {
    static let shared = MacSender()

    @Published private(set) var macName: String?
    @Published private(set) var status = ""
    @Published private(set) var busy = false

    private var key: Data?
    private var latest: [Race] = []
    private var again = false

    private init() {
        key = UserDefaults.standard.data(forKey: "macLinkKey")
        macName = key == nil ? nil : (UserDefaults.standard.string(forKey: "macLinkName") ?? "Mac")
    }

    /// Takes a pairing link from the Mac. Returns the Mac's name, or nil if the link isn't one.
    @discardableResult
    func pair(_ url: URL) -> String? {
        guard url.scheme == "docktimer", url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let text = items.first(where: { $0.name == "key" })?.value,
              let key = Data(base64Encoded: text), key.count == 32 else { return nil }
        let name = items.first { $0.name == "name" }?.value ?? "Mac"
        UserDefaults.standard.set(key, forKey: "macLinkKey")
        UserDefaults.standard.set(name, forKey: "macLinkName")
        self.key = key
        macName = name
        status = "Paired. Videos go across when both are on the same Wi-Fi."
        sync(latest)
        return name
    }

    func unpair() {
        UserDefaults.standard.removeObject(forKey: "macLinkKey")
        UserDefaults.standard.removeObject(forKey: "macLinkName")
        key = nil
        macName = nil
        status = ""
    }

    /// Sends whatever the Mac doesn't have yet. Safe to call often; does nothing until paired.
    func sync(_ races: [Race]) {
        latest = races
        guard let key, let macName else { return }
        if busy {
            again = true
            return
        }
        busy = true
        Task {
            repeat {
                again = false
                let items = Self.items(latest)
                let extras = await TapeJoin.forMac(SessionRecorder.shared.tapes, races: latest)
                if items.isEmpty, extras.isEmpty {
                    status = "No race videos to send."
                } else {
                    status = "Looking for \(macName)…"
                    status = await Self.transfer(items, extras: extras, key: key, macName: macName) { [weak self] text in
                        Task { @MainActor in self?.status = text }
                    }
                }
            } while again
            busy = false
        }
    }

    /// Sends again with the races last given (a session recording has just finished).
    func syncAgain() { sync(latest) }

    /// A session recording for the Mac: one sound file and a small file describing it.
    struct Extra: Sendable {
        let name: String
        let sound: URL
        let details: Data
    }

    private struct Item: Sendable {
        let name: String
        let video: URL
        var sound: URL?
        let results: Data
    }

    private static func items(_ races: [Race]) -> [Item] {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd_HHmmss"
        return races.compactMap { race in
            guard let file = race.video, FileManager.default.fileExists(atPath: Store.videoURL(file).path) else { return nil }
            // A video cut down to the finishes gets its own name, so it never replaces a whole one on the Mac.
            let name = "\(stamp.string(from: race.startedAt))_\(race.id.uuidString.prefix(8))"
                + (file.hasSuffix("-finish.mov") ? "-finish" : "")
            var details = RaceExport.details(race)
            details["savedAs"] = name + ".mov"
            if let taps = race.tappedSplits { details["finishesAsTapped"] = taps }
            var sound: URL?
            if let file = race.sound, FileManager.default.fileExists(atPath: Store.soundURL(file).path) {
                sound = Store.soundURL(file)
                details["soundSavedAs"] = name + ".m4a"
            }
            let results = (try? JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return Item(name: name, video: Store.videoURL(file), sound: sound, results: results)
        }
    }

    private struct Problem: Error {
        let text: String
    }

    /// Runs off the main thread: reading a gigabyte of video must not freeze the screen.
    private nonisolated static func transfer(_ items: [Item], extras: [Extra], key: Data, macName: String,
                                             progress: @escaping @Sendable (String) -> Void) async -> String {
        let found = await findMac(named: macName)
        guard let endpoint = found.endpoint else {
            return found.denied ? "Allow Local Network for Dock Timer in Settings to reach \(macName)."
                : "\(macName) isn't on this Wi-Fi right now. Videos will go when it is."
        }
        let connection = NWConnection(to: endpoint, using: MacLinkWire.parameters(key: key))
        defer { connection.cancel() }
        var sent = 0
        var sentSounds = 0
        do {
            try await ready(connection)
            for (index, item) in items.enumerated() {
                let size = (try? FileManager.default.attributesOfItem(atPath: item.video.path)[.size] as? Int64) ?? nil
                guard let size else { continue }
                try await connection.sendAll(MacLinkWire.frame(.init(name: item.name + ".mov", size: size)))
                let answer = try await connection.receiveExactly(1)[0]
                if answer == MacLinkWire.send {
                    progress("Sending video \(index + 1) of \(items.count) to \(macName)…")
                    let file = try FileHandle(forReadingFrom: item.video)
                    defer { try? file.close() }
                    var left = size
                    while left > 0 {
                        guard let data = try file.read(upToCount: Int(min(left, Int64(MacLinkWire.chunk)))), !data.isEmpty else {
                            throw Problem(text: "A video changed while it was being sent.")
                        }
                        try await connection.sendAll(data)
                        left -= Int64(data.count)
                    }
                    guard try await connection.receiveExactly(1)[0] == MacLinkWire.saved else {
                        throw Problem(text: "\(macName) could not save a video.")
                    }
                    sent += 1
                } else if answer != MacLinkWire.skip {
                    throw Problem(text: "\(macName) answered in a way this version doesn't understand.")
                }
                // The race sound is small enough to send in one piece.
                if let sound = item.sound, let data = try? Data(contentsOf: sound), !data.isEmpty {
                    try await connection.sendAll(MacLinkWire.frame(.init(name: item.name + ".m4a", size: Int64(data.count))))
                    if try await connection.receiveExactly(1)[0] == MacLinkWire.send {
                        try await connection.sendAll(data)
                        _ = try await connection.receiveExactly(1)
                    }
                }
                // The results file goes every time: it is small, and finishes get moved in review.
                try await connection.sendAll(MacLinkWire.frame(.init(name: item.name + ".json", size: Int64(item.results.count))))
                if try await connection.receiveExactly(1)[0] == MacLinkWire.send {
                    try await connection.sendAll(item.results)
                    _ = try await connection.receiveExactly(1)
                }
            }
            for (index, extra) in extras.enumerated() {
                guard let data = try? Data(contentsOf: extra.sound, options: .mappedIfSafe), !data.isEmpty else { continue }
                try await connection.sendAll(MacLinkWire.frame(.init(name: extra.name + ".m4a", size: Int64(data.count))))
                if try await connection.receiveExactly(1)[0] == MacLinkWire.send {
                    progress("Sending session recording \(index + 1) of \(extras.count) to \(macName)…")
                    var from = 0
                    while from < data.count {
                        let to = min(data.count, from + MacLinkWire.chunk)
                        try await connection.sendAll(data.subdata(in: from..<to))
                        from = to
                    }
                    guard try await connection.receiveExactly(1)[0] == MacLinkWire.saved else {
                        throw Problem(text: "\(macName) could not save a session recording.")
                    }
                    sentSounds += 1
                }
                try await connection.sendAll(MacLinkWire.frame(.init(name: extra.name + ".json", size: Int64(extra.details.count))))
                if try await connection.receiveExactly(1)[0] == MacLinkWire.send {
                    try await connection.sendAll(extra.details)
                    _ = try await connection.receiveExactly(1)
                }
            }
        } catch let problem as Problem {
            return problem.text
        } catch {
            return sent > 0 ? "Sent \(sent) videos, then lost \(macName). The rest go next time."
                : "Couldn't connect to \(macName). If it was set up again, scan its pairing code again."
        }
        let sounds = extras.isEmpty ? "" : " \(extras.count) session recording\(extras.count == 1 ? "" : "s") too\(sentSounds > 0 ? " (\(sentSounds) new)" : "")."
        return (sent == 0 ? "All \(items.count) race videos are on \(macName)."
            : "Sent \(sent) new video\(sent == 1 ? "" : "s"). All \(items.count) are on \(macName).") + sounds
    }

    /// One answer only, however many callbacks fire.
    private final class Once<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var done: ((Value) -> Void)?
        init(_ done: @escaping (Value) -> Void) { self.done = done }
        func callAsFunction(_ value: Value) {
            lock.lock()
            let action = done
            done = nil
            lock.unlock()
            action?(value)
        }
    }

    private nonisolated static func findMac(named name: String) async -> (endpoint: NWEndpoint?, denied: Bool) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(endpoint: NWEndpoint?, denied: Bool), Never>) in
            let browser = NWBrowser(for: .bonjour(type: MacLinkWire.service, domain: nil), using: NWParameters())
            let finish = Once<(endpoint: NWEndpoint?, denied: Bool)> { result in
                browser.cancel()
                continuation.resume(returning: result)
            }
            browser.browseResultsChangedHandler = { results, _ in
                // Any Mac advertising the service is tried; only the paired one can complete the handshake.
                let match = results.first { result in
                    if case .service(let found, _, _, _) = result.endpoint { return found == name }
                    return false
                } ?? results.first
                if let match { finish((match.endpoint, false)) }
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed: finish((nil, false))
                case .waiting: finish((nil, true))
                default: break
                }
            }
            browser.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { finish((nil, false)) }
        }
    }

    private nonisolated static func ready(_ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let finish = Once<Error?> { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(nil)
                case .failed(let error), .waiting(let error): finish(error)
                case .cancelled: finish(NWError.posix(.ECANCELED))
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { finish(NWError.posix(.ETIMEDOUT)) }
        }
    }
}

/// History's section for the Mac link.
struct MacLinkSection: View {
    @ObservedObject var sender = MacSender.shared
    let races: [Race]

    var body: some View {
        Section {
            if let name = sender.macName {
                HStack {
                    Label("Paired with \(name)", systemImage: "laptopcomputer")
                    Spacer()
                    if sender.busy { ProgressView() }
                }
                if !sender.status.isEmpty {
                    Text(sender.status).font(.footnote).foregroundColor(.secondary)
                }
                Button("Send now") { sender.sync(races) }.disabled(sender.busy)
                Button("Unpair", role: .destructive) { sender.unpair() }
            } else {
                Text("Not set up. On the Mac, run scripts/mac-receiver/install.sh from the Dock Timer folder, then point this phone's camera at the code it shows.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("Send videos to my Mac (Labs)")
        } footer: {
            Text("Race videos and their results go straight from this phone to the paired Mac over your Wi-Fi, encrypted, whenever Dock Timer is open and the Mac is on the same network. Nothing is uploaded to the internet. Videos stay on the phone too.")
        }
    }
}
