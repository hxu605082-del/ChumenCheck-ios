import SwiftUI

@MainActor
struct RootView: View {
    @EnvironmentObject private var coordinator: DepartureCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PreferenceKeys.didCompleteOnboarding) private var didCompleteOnboarding = false

    private var checkPresentation: Binding<Bool> {
        Binding(
            get: { coordinator.isCheckPresented },
            set: { newValue in
                if !newValue {
                    coordinator.forceDismissCheckWithoutRecording()
                }
            }
        )
    }

    var body: some View {
        Group {
            if didCompleteOnboarding {
                MainTabView()
            } else {
                OnboardingView(isReview: false)
            }
        }
        .onAppear { coordinator.start() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                coordinator.appDidBecomeActive()
            }
        }
        .fullScreenCover(isPresented: checkPresentation) {
            CheckView()
                .environmentObject(coordinator)
        }
    }
}
