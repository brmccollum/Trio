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

    init() {
        // Ready for the Apple Watch tap pad even when the phone app is woken in the background.
        WatchLink.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    // Never let the screen dim or lock while timing.
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                .onOpenURL { url in
                    pairedWith = MacSender.shared.pair(url)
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
