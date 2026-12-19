import SwiftUI

@MainActor
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmSignOut = false
    @State private var confirmKeychainReset = false
    @State private var keychainResetResult: String?
    @State private var cacheSize = ""
    @ObservedObject private var server = InstallServer.shared
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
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
                    Toggle("Parallel downloading", isOn: $model.parallelDownload)
                    if model.parallelDownload {
                        Stepper("Split parts: \(model.downloadSplitParts)", value: $model.downloadSplitParts, in: 2...16)
                    }
                } header: {
                    Text("Downloads")
                } footer: {
                    Text(model.parallelDownload
                         ? "Splits the first sign-in's Apple components download across \(model.downloadSplitParts) simultaneous connections, like a download manager. App downloads are unchanged."
                         : "The Apple components for the first sign-in download over one connection.")
                }

                Section {
                    Picker(selection: $model.region) {
                        ForEach(StoreRegion.all) { region in
                            Text(region.name).tag(region.code)
                        }
                    } label: {
                        Label("Store region", systemImage: "globe")
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text("Store")
                } footer: {
                    Text("Apps are searched and charts are loaded from this region's store. Downloads always use your Apple ID's own region.")
                }

                Section {
                    Picker(selection: $model.versionServer) {
                        ForEach(VersionServer.allCases) { server in
                            Text(server.label).tag(server)
                        }
                    } label: {
                        Label("Default version server", systemImage: "list.bullet.rectangle.portrait")
                    }
                    .pickerStyle(.navigationLink)
                } header: {
                    Text("Versions")
                } footer: {
                    Text(model.versionServer.footer + " Applies the next time you open an app.")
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

                Section {
                    Button("Clear version cache", role: .destructive) { model.clearVersionCache() }
                    Button("Remove keychain file", role: .destructive) { confirmKeychainReset = true }
                } header: {
                    Text("Troubleshooting")
                } footer: {
                    Text("Use Clear version cache when version dates look wrong; they refill from the servers as you scroll. If sign-in keeps failing with “keychain file could not be decrypted”, the encrypted sign-in data is damaged, for example after restoring a backup. Removing it signs you out; sign in again afterwards.")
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
            .confirmationDialog("Remove the keychain file?", isPresented: $confirmKeychainReset, titleVisibility: .visible) {
                Button("Remove keychain file", role: .destructive) {
                    Task {
                        await model.removeKeychainFile()
                        keychainResetResult = model.loginError == nil
                            ? "Removed. Sign in again to set this device up."
                            : model.loginError
                    }
                }
            } message: {
                Text("PancakeRestore forgets the damaged sign-in data on this device. You'll stay signed out until you sign in again.")
            }
            .alert("Remove keychain file", isPresented: Binding(get: { keychainResetResult != nil }, set: { if !$0 { keychainResetResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(keychainResetResult ?? "")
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
