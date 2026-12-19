import SwiftUI

// The account sheet from the profile button, built like the App Store's
// account page: the Apple ID at the top, then Downloads, Console and
// Settings, and sign-out at the bottom. One stack, so pages push inside the
// sheet like sub-pages of the store.
@MainActor
struct AccountSheetView: View {
    var initial: StoreSheet

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var path: [StoreSheet] = []
    @ObservedObject private var store = DownloadProgressStore.shared

    var body: some View {
        NavigationStack(path: $path) {
            hub
                .navigationDestination(for: StoreSheet.self) { destination in
                    switch destination {
                    case .account: hub
                    case .downloads: DownloadsView()
                    case .console: ConsoleView()
                    case .settings: SettingsView()
                    }
                }
        }
        .onAppear {
            if initial != .account, path.isEmpty { path = [initial] }
        }
    }

    private var hub: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    StoreAvatar(name: model.account?.name ?? "", email: model.account?.email ?? "", size: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName)
                            .font(.headline)
                        Text(model.account?.email ?? "Signed in")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Library") {
                row(.downloads, icon: "tray.and.arrow.down.fill", tint: .blue) {
                    HStack(spacing: 8) {
                        Text("Downloads")
                        if model.downloading != nil {
                            ProgressRing(progress: store.download)
                                .frame(width: 18, height: 18)
                        }
                    }
                }
                row(.console, icon: "terminal.fill", tint: .purple) {
                    Text("Console")
                }
                row(.settings, icon: "gearshape.fill", tint: .gray) {
                    Text("Settings")
                }
            }

            Section {
                Button(role: .destructive) {
                    Task {
                        await model.signOut()
                        dismiss()
                    }
                } label: {
                    Text("Sign Out").frame(maxWidth: .infinity)
                }
            } footer: {
                Text("Signing out keeps downloaded IPAs and clears Apple's session on this device.")
            }

            Section {
            } footer: {
                MadeByFooter()
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Done") { dismiss() }
            }
        }
        .readableWidth()
    }

    private var displayName: String {
        if let name = model.account?.name, !name.isEmpty { return name }
        return model.account?.email ?? "Apple ID"
    }

    private func row<Label: View>(
        _ destination: StoreSheet,
        icon: String,
        tint: Color,
        @ViewBuilder label: () -> Label
    ) -> some View {
        NavigationLink(value: destination) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint))
                label()
            }
            .padding(.vertical, 2)
        }
    }
}
