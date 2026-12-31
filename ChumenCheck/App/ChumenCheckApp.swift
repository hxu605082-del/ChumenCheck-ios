import SwiftUI
import SwiftData

@main
@MainActor
struct ChumenCheckApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = DepartureCoordinator.shared
    private let container: ModelContainer

    init() {
        PreferenceKeys.registerDefaults()
        let persistence = PersistenceController.shared
        persistence.seedDefaultsIfNeeded()
        container = persistence.container
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(coordinator)
                // Keep the container on the content view rather than on the
                // Scene: App Playgrounds on iPad has been observed to treat
                // the Scene-level form as read-only in some OS versions.
                .modelContainer(container)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
    }
}
