import SwiftUI

@main
struct PancakeRestoreApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task {
                    ConsoleLog.shared.start()
                    await model.refreshAccount()
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            Group {
                if !model.checkedAccount {
                    ProgressView()
                } else if model.account == nil {
                    SignInView()
                } else {
                    DowngradeView()
                }
            }
            .tabItem { Label("Downgrade", systemImage: "clock.arrow.circlepath") }

            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "tray.and.arrow.down") }

            ConsoleView()
                .tabItem { Label("Console", systemImage: "terminal") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
