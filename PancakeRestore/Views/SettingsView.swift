import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmSignOut = false
    @State private var cacheSize = ""
    @ObservedObject private var server = InstallServer.shared
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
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
                    Toggle("Remember password", isOn: $model.rememberPassword)
                } header: {
                    Text("Security")
                } footer: {
                    Text(model.rememberPassword
                         ? "Your password is kept encrypted on this device so PancakeRestore can sign you back in when Apple asks."
                         : "Your password is never stored. You'll need to sign in again each time Apple ends your session, which can be every few days.")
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
                    LabeledContent("Version", value: "\(UpdateChecker.currentVersion) (\(UpdateChecker.currentBuild))")
                    if let release = updates.available {
                        Link("Get PancakeRestore \(release.version)", destination: release.htmlURL)
                    }
                    Button {
                        Task { await updates.check() }
                    } label: {
                        HStack {
                            Text(updates.checking ? "Checking…" : "Check for Updates")
                            Spacer()
                            if !updates.checking {
                                if updates.failed {
                                    Text("Couldn't check").foregroundStyle(.secondary)
                                } else if updates.latest != nil && updates.available == nil {
                                    Text("Up to date").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .disabled(updates.checking)
                    Text("PancakeRestore uses ipatool's App Store code, running Apple's signing components in the Unicorn interpreter. No jailbreak or JIT needed.")
                        .font(.footnote)
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .readableWidth()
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
