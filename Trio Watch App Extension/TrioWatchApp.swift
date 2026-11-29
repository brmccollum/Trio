import SwiftUI
import UserNotifications

@main struct TrioWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        WatchNotificationHandler.shared.configure()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
                // Screenshot aid, simulator debug builds only: `-BaysylShowComplication 1`.
                if ComplicationGalleryDebugView.isRequested {
                    ComplicationGalleryDebugView()
                } else {
                    TrioMainWatchView()
                }
            #else
                TrioMainWatchView()
            #endif
        }
        .onChange(of: scenePhase) { _, newScenePhase in
            if newScenePhase == .background {
                Task {
                    await WatchLogger.shared.flushPersistedLogs()
                }
            }
        }
    }
}
