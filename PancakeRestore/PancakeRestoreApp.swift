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
                .task {
                    await UpdateChecker.shared.check()
                }
                .onOpenURL { url in
                    model.importIPA(url)
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView(selection: $model.tab) {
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
            .tag(AppTab.downgrade)

            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "tray.and.arrow.down") }
                .tag(AppTab.downloads)

            ConsoleView()
                .tabItem { Label("Console", systemImage: "terminal") }
                .tag(AppTab.console)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }
}
