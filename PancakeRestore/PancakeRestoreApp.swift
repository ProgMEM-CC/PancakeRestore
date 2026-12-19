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
        Group {
            if !model.checkedAccount {
                ProgressView()
            } else if model.account == nil {
                SignInView()
            } else {
                TabView(selection: $model.tab) {
                    TodayView()
                        .tabItem { Label("Today", systemImage: "newspaper") }
                        .tag(AppTab.today)

                    ChartListView(title: "Games", kinds: (.topFreeGames, .topPaidGames))
                        .tabItem { Label("Games", systemImage: "gamecontroller") }
                        .tag(AppTab.games)

                    ChartListView(title: "Apps", kinds: (.topFreeApps, .topPaidApps))
                        .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                        .tag(AppTab.apps)

                    ArcadeView()
                        .tabItem { Label("Arcade", systemImage: "arcade.stick") }
                        .tag(AppTab.arcade)

                    DowngradeView()
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }
                        .tag(AppTab.downgrade)
                }
            }
        }
        .sheet(item: $model.sheet) { kind in
            AccountSheetView(initial: kind)
        }
        .alert(
            "Can't get this app",
            isPresented: Binding(
                get: { model.storeAlert != nil || model.importError != nil },
                set: { if !$0 { model.storeAlert = nil; model.importError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.storeAlert ?? model.importError ?? "")
        }
    }
}
