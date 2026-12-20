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
    @Environment(\.scenePhase) private var scenePhase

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

                    ChartListView(title: "Games", free: .topFreeGames, paid: .topPaidGames, chips: GenreChip.games)
                        .tabItem { Label("Games", systemImage: "gamecontroller") }
                        .tag(AppTab.games)

                    ChartListView(title: "Apps", free: .topFreeApps, paid: .topPaidApps, chips: GenreChip.apps)
                        .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                        .tag(AppTab.apps)

                    DowngradeView()
                        .tabItem { Label("Search", systemImage: "magnifyingglass") }
                        .tag(AppTab.downgrade)

                    TestFlightView()
                        .tabItem { Label("TestFlight", systemImage: "paperplane.fill") }
                        .tag(AppTab.testflight)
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
        .onAppear { InstallLedger.shared.reconcile() }
        .onChange(of: scenePhase) { phase in
            // Coming back to the foreground is when apps could have been
            // deleted from the Home Screen: re-check every recorded install
            // so OPEN pills flip to the store's cloud/GET state right away.
            if phase == .active {
                InstallLedger.shared.reconcile()
            }
        }
    }
}
