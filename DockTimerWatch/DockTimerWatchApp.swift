import SwiftUI

@main
struct DockTimerWatchApp: App {
    @StateObject private var race = WatchRace()

    var body: some Scene {
        WindowGroup {
            WatchPadView(race: race)
        }
    }
}
