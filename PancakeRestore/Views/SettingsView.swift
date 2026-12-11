import SwiftUI

@MainActor
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmSignOut = false
    @State private var cacheSize = ""

    var body: some View {
        @Bindable var model = model
        @Bindable var server = InstallServer.shared

        NavigationStack {
            Form {
                Section("Account") {
                    if let account = model.account {
                        LabeledContent("Apple ID", value: account.email)
                        if !account.name.isEmpty { LabeledContent("Name", value: account.name) }
                        Button("Sign Out", role: .destructive) { confirmSignOut = true }
                    } else {
                        Text("Not signed in").foregroundStyle(.secondary)
                    }
                }

                Section {
                    Toggle("Get licence for free apps", isOn: $model.acquireLicense)
                } footer: {
                    Text("If this Apple ID has never downloaded a free app, PancakeRestore \"gets\" it first, as the App Store's Get button does. Paid apps are never bought.")
                }

                Section {
                    Toggle("Quick version history", isOn: $model.quickHistory)
                } footer: {
                    Text("Fills in every version number at once from apis.bilin.eu.org, the service PancakeStore used, instead of asking Apple one version at a time. The service only receives the app ID.")
                }

                Section {
                    TextField("Manifest service", text: $server.manifestService)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Reset to default") { server.manifestService = InstallServer.defaultManifestService }
                } header: {
                    Text("Install")
                } footer: {
                    Text("iOS only installs from an HTTPS manifest. This service receives the bundle ID, version and a 127.0.0.1 address; the IPA itself stays on this device.")
                }

                Section {
                    LabeledContent("Cached Apple components", value: cacheSize)
                    Button("Clear cache", role: .destructive) {
                        clearCaches()
                    }
                } footer: {
                    Text("About 242 MB downloaded from Apple on first sign-in. Clearing it means the next sign-in downloads it again.")
                }

                Section("About") {
                    Text("PancakeRestore uses ipatool's App Store code, running Apple's signing components in the Unicorn interpreter. No jailbreak or JIT needed.")
                        .font(.footnote)
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .navigationTitle("Settings")
            .onAppear { cacheSize = measureCaches() }
            .confirmationDialog("Sign out of \(model.account?.email ?? "")?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
            }
        }
    }

    private var cachesDirectory: URL { URL.cachesDirectory }

    private func measureCaches() -> String {
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: cachesDirectory, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let file as URL in enumerator {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }

    private func clearCaches() {
        let items = (try? FileManager.default.contentsOfDirectory(at: cachesDirectory, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? FileManager.default.removeItem(at: item) }
        cacheSize = measureCaches()
    }
}
