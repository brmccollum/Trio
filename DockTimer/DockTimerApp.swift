import SwiftUI
import UIKit

/// Which ways the screen may turn right now. The main race screen allows landscape; a running race holds
/// the screen the way it started (the video is written that way up); every other screen is upright.
enum OrientationLock {
    static private(set) var mask: UIInterfaceOrientationMask = .allButUpsideDown

    @MainActor
    static func set(_ new: UIInterfaceOrientationMask) {
        guard new != mask else { return }
        mask = new
        CrashLog.note("turn lock \(new.rawValue), facing \(facing.rawValue)")
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let each = controller {
                    each.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = each.presentedViewController
                }
            }
            if new == .portrait {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            } else if new == .allButUpsideDown {
                // Free to turn again: go to the way the phone is actually being held.
                // (The phone's "landscape left" is the screen's "landscape right".)
                switch UIDevice.current.orientation {
                case .landscapeLeft: scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { _ in }
                case .landscapeRight: scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft)) { _ in }
                default: break
                }
            }
        }
    }

    /// The way the screen is turned now.
    @MainActor
    static var facing: UIInterfaceOrientation {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { return scene.interfaceOrientation }
        return .portrait
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}

@main
struct DockTimerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// The Mac just paired with (Labs: send videos to my Mac).
    @State private var pairedWith: String?
    @State private var rosterLoaded: Int?

    @State private var crashReport: String?

    init() {
        _crashReport = State(initialValue: CrashLog.install())
        AudioShare.atLaunch()
        // Ready for the Apple Watch tap pad even when the phone app is woken in the background.
        WatchLink.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    // Never let the screen dim or lock while timing.
                    UIApplication.shared.isIdleTimerDisabled = true
                    SessionRecorder.shared.wake()
                }
                .onOpenURL { url in
                    if let count = Roster.load(url) {
                        rosterLoaded = count
                    } else {
                        pairedWith = MacSender.shared.pair(url)
                    }
                }
                .alert(crashReport?.contains("What stopped it") == true ? "Dock Timer closed by itself last time" : "Dock Timer froze last time", isPresented: Binding(
                    get: { crashReport != nil }, set: { if !$0 { crashReport = nil } }
                )) {
                    Button("Copy the report") { UIPasteboard.general.string = crashReport }
                    Button("Not now", role: .cancel) {}
                } message: {
                    Text("Sorry about that. Copy the report and paste it to whoever looks after the app, so it can be fixed. It is also kept in History > Labs.")
                }
                .alert("Roster updated", isPresented: Binding(
                    get: { rosterLoaded != nil }, set: { if !$0 { rosterLoaded = nil } }
                )) {
                    Button("OK") {}
                } message: {
                    Text("\(rosterLoaded ?? 0) names came in. New ones were added; ones you already had kept their place. See History > Labs > Roster.")
                }
                .alert("Paired with \(pairedWith ?? "")", isPresented: Binding(
                    get: { pairedWith != nil }, set: { if !$0 { pairedWith = nil } }
                )) {
                    Button("OK") {}
                } message: {
                    Text("Race videos will go to it whenever Dock Timer is open and both are on the same Wi-Fi. See History for progress.")
                }
        }
    }
}

// MARK: - Crash notes

private var crashFile: Int32 = -1
private let crashFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 48)

private func crashSignal(_ number: Int32) {
    if crashFile >= 0 {
        var line: [UInt8] = Array("signal ".utf8) + [UInt8(48 + (number / 10) % 10), UInt8(48 + number % 10), 10]
        _ = write(crashFile, &line, line.count)
        let count = backtrace(crashFrames, 48)
        backtrace_symbols_fd(crashFrames, count, crashFile)
    }
    signal(number, SIG_DFL)
    raise(number)
}

/// Writes down why the app died, and the last few things it was doing, so the next launch can show it.
/// Nothing leaves the phone unless the coach copies the report out.
enum CrashLog {
    private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    private static let crash = folder.appendingPathComponent("crash.txt")
    private static let crumbsFile = folder.appendingPathComponent("crumbs.txt")
    private static var crumbs: [String] = []
    private static let lock = NSLock()
    static let reportKey = "lastCrashReport"

    /// Call once at launch. Returns the report from the last run if it crashed.
    @discardableResult
    static func install() -> String? {
        var report: String?
        let frozen = (try? String(contentsOf: stallFile, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: stallFile)
        let crashed = (try? String(contentsOf: crash, encoding: .utf8)) ?? ""
        if crashed.isEmpty, !frozen.isEmpty {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            report = "Dock Timer build \(version), iOS \(UIDevice.current.systemVersion)\nThe screen froze:\n\(frozen)"
            UserDefaults.standard.set(report, forKey: reportKey)
        }
        if let text = try? String(contentsOf: crash, encoding: .utf8), !text.isEmpty {
            let before = (try? String(contentsOf: crumbsFile, encoding: .utf8)) ?? ""
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            report = "Dock Timer build \(version), iOS \(UIDevice.current.systemVersion)\n"
                + "Last steps:\n\(before)\nWhat stopped it:\n\(String(text.prefix(6000)))"
                + (frozen.isEmpty ? "" : "\nIt also froze before that:\n\(frozen)")
            UserDefaults.standard.set(report, forKey: reportKey)
        }
        try? FileManager.default.removeItem(at: crash)
        try? FileManager.default.removeItem(at: crumbsFile)
        crashFile = open(crash.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        NSSetUncaughtExceptionHandler { exception in
            let text = "Exception \(exception.name.rawValue): \(exception.reason ?? "no reason")\n"
                + exception.callStackSymbols.prefix(30).joined(separator: "\n") + "\n"
            var bytes = Array(text.utf8)
            if crashFile >= 0 { _ = write(crashFile, &bytes, bytes.count) }
        }
        for number in [SIGABRT, SIGTRAP, SIGILL, SIGSEGV, SIGBUS, SIGFPE] { signal(number, crashSignal) }
        note("launch")
        watchForFreezes()
        #if targetEnvironment(simulator)
        // Simulator check of the catcher itself: -crashNow (an exception) or -trapNow (a Swift trap).
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-crashNow") || arguments.contains("-trapNow") || arguments.contains("-freezeNow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                note("about to crash on purpose")
                if arguments.contains("-freezeNow") { Thread.sleep(forTimeInterval: 9); return }
                if arguments.contains("-crashNow") {
                    NSException(name: .invalidArgumentException, reason: "crash test", userInfo: nil).raise()
                } else {
                    let empty: [Int] = []
                    _ = empty[arguments.count]
                }
            }
        }
        #endif
        return report
    }

    private static let stallFile = folder.appendingPathComponent("stall.txt")
    private static var answered = true

    /// A side thread asks the main thread to answer once a second. Five seconds without an answer is a
    /// frozen screen: it is written down at once (iOS may kill the app before it recovers), with the last
    /// steps, and the length is updated while it lasts.
    private static func watchForFreezes() {
        let thread = Thread {
            var silent = 0
            var worst = 0
            var steps = ""
            while true {
                lock.lock(); let ok = answered; answered = false; lock.unlock()
                if ok {
                    silent = 0
                } else {
                    silent += 1
                    if silent == 5 { lock.lock(); steps = crumbs.suffix(12).joined(separator: "\n"); lock.unlock() }
                    if silent >= 5, silent > worst || silent == 5 {
                        worst = max(worst, silent)
                        let text = "Frozen for at least \(silent) s. Last steps before it:\n\(steps)\n"
                        try? text.write(to: stallFile, atomically: true, encoding: .utf8)
                    }
                }
                DispatchQueue.main.async { lock.lock(); answered = true; lock.unlock() }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        thread.name = "freeze watch"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// One short line about what the app is doing now. The last 40 are kept.
    static func note(_ what: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        lock.lock()
        crumbs.append("\(stamp) \(what)")
        if crumbs.count > 40 { crumbs.removeFirst(crumbs.count - 40) }
        let text = crumbs.joined(separator: "\n")
        lock.unlock()
        try? text.write(to: crumbsFile, atomically: true, encoding: .utf8)
    }
}
