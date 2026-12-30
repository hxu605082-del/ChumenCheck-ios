import SwiftUI

@MainActor
struct MainTabView: View {
    var body: some View {
        TabView {
            ChecklistView()
                .tabItem { Label("清单", systemImage: "checklist") }

            PlacesView()
                .tabItem { Label("地点", systemImage: "mappin.and.ellipse") }

            StatsView()
                .tabItem { Label("记录", systemImage: "chart.bar") }

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .tint(Theme.accent)
    }
}
