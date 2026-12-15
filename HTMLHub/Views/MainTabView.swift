import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView()
                .tabItem {
                    Label("HTML 库", systemImage: "square.grid.2x2.fill")
                }
                .tag(0)

            LANSyncView()
                .tabItem {
                    Label("局域网同步", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                }
                .tag(1)

            AgentStudioView()
                .tabItem {
                    Label("Agent 在线", systemImage: "bolt.horizontal.circle.fill")
                }
                .tag(2)

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
        .fullScreenCover(item: $appState.activeProject) { project in
            HTMLViewerScreen(project: project)
                .environmentObject(appState)
        }
    }
}
