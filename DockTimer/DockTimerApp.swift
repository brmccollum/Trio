import SwiftUI
import UIKit

@main
struct DockTimerApp: App {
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
