import SwiftUI

@main
struct EcoboxWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        PhoneLink.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await PhoneLink.shared.refreshServer() }
                WatchPlayer.shared.retryUnsavedPositions()
            } else {
                WatchPlayer.shared.savePosition()
            }
        }
    }
}
