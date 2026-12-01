import SwiftUI
import UIKit

@main
struct DockTimerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onAppear {
                    // Never let the screen dim or lock while timing.
                    UIApplication.shared.isIdleTimerDisabled = true
                }
        }
    }
}
