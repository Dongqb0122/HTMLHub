import SwiftUI

@main
struct HTMLHubApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(appState)
                .onOpenURL { url in
                    appState.importIncomingFileURL(url)
                }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .active {
                        appState.handleSceneDidBecomeActive()
                    }
                }
                .overlay(alignment: .bottom) {
                    if let toast = appState.toastMessage {
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.82))
                            .clipShape(Capsule())
                            .padding(.bottom, 76)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .animation(.easeInOut(duration: 0.2), value: appState.toastMessage)
                    }
                }
        }
    }
}
