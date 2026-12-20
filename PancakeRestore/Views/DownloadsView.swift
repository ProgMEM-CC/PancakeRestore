import SwiftUI

// The Downloads tab, styled after the App Store: the running download first
// (with the same circular progress as the store), then cards for each IPA.
@MainActor
struct DownloadsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ledger = InstallLedger.shared
    @State private var files: [URL] = []
    @State private var packages: [URL: DownloadedPackage] = [:]
    @State private var installError: String?
    @State private var confirmDeleteAll = false
    @ObservedObject private var server = InstallServer.shared

    var body: some View {
        List {
                if model.downloading != nil {
                    activeSection
                }

                if files.isEmpty && model.downloading == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("No downloads")
                            .font(.title3.weight(.semibold))
                        Text("IPAs you download appear here and in the Files app under PancakeRestore › IPAs.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else if !files.isEmpty {
                    Section {
                        ForEach(files, id: \.self) { file in
                            row(file)
                                .task(id: file) { await loadPackage(file) }
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 16 + 52 + 12 }
                        }
                        .onDelete { offsets in
                            for index in offsets { try? FileManager.default.removeItem(at: files[index]) }
                            reload()
                        }
                    } footer: {
                        Text("After installing, turn off Settings › App Store › App Updates, or iOS may update the app back. You can also share an IPA from Files or AirDrop to PancakeRestore to add it here; only App Store IPAs with their licence will install.")
                    }
                }

                if let serving = server.serving {
                    Section {
                        Text("Serving \(serving.lastPathComponent) to the installer: \(ByteCountFormatter.string(fromByteCount: server.bytesSent, countStyle: .file)) sent.")
                        Button("Stop", role: .destructive) { server.stop() }
                    } footer: {
                        Text("Keep PancakeRestore open until the app finishes installing.")
                    }
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .background(Color(.systemBackground))
            .readableWidth(background: Color(.systemBackground))
            .navigationTitle("Downloads")
            .toolbar {
                if !files.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Delete All", role: .destructive) { confirmDeleteAll = true }
                    }
                }
            }
            .onAppear(perform: reload)
            .onChange(of: model.downloadsRevision) { _ in reload() }
            .onReceive(NotificationCenter.default.publisher(for: .pancakeDownloadsChanged)) { _ in
                // TestFlight downloads land in the same IPAs directory.
                reload()
            }
            .refreshable { reload() }
            .alert("Delete all downloads?", isPresented: $confirmDeleteAll) {
                Button("Delete All", role: .destructive) { deleteAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes \(files.count) IPA \(files.count == 1 ? "file" : "files") from this device.")
            }
            .alert("Install failed", isPresented: Binding(get: { installError != nil }, set: { if !$0 { installError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(installError ?? "")
            }
            .alert("Couldn't add IPA", isPresented: Binding(get: { model.importError != nil }, set: { if !$0 { model.importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.importError ?? "")
            }
    }

    // The running download, shown the way the App Store shows one: icon,
    // title, a circular progress ring and a stop button.
    @ViewBuilder
    private var activeSection: some View {
        Section("Downloading") {
            HStack(spacing: 12) {
                AppIcon(url: model.selected?.artworkURL, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.selected?.title ?? model.app?.name ?? "Download")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if let id = model.downloading,
                       let info = model.details[id], !info.displayVersion.isEmpty {
                        Text("Version \(info.displayVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Downloading…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                ActiveDownloadRing { model.cancelDownload() }
            }
            .padding(.vertical, 2)
            ProgressCard(kind: .download)
        }
    }

    // A downloaded IPA as a card: icon, name and details, with an INSTALL
    // pill and a share button like the App Store uses. Once the app is on
    // the device the pill turns into OPEN, with Reinstall in the long-press
    // menu for putting the same IPA back over it.
    private func row(_ file: URL) -> some View {
        let package = packages[file]
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(.systemGray5))
                .frame(width: 52, height: 52)
                .overlay(
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.secondary)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(title(of: file, package))
                    .font(.body)
                    .lineLimit(1)
                Text(details(of: file, package))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(spacing: 6) {
                if let package, ledger.contains(package.bundleId) {
                    StorePillButton(title: "Open", filled: false) {
                        InstalledApps.openApp(package.bundleId)
                    }
                } else {
                    StorePillButton(title: "Install") { install(file) }
                }
                ShareLink(item: file) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.blue)
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                install(file)
            } label: {
                Label("Reinstall", systemImage: "arrow.clockwise.app")
            }
            Button(role: .destructive) {
                try? FileManager.default.removeItem(at: file)
                if let package { ledger.forget(package.bundleId) }
                reload()
            } label: {
                Label("Delete IPA", systemImage: "trash")
            }
        }
    }

    private func title(of file: URL, _ package: DownloadedPackage?) -> String {
        guard let package else { return file.deletingPathExtension().lastPathComponent }
        return package.name.isEmpty ? package.bundleId : package.name
    }

    private func details(of file: URL, _ package: DownloadedPackage?) -> String {
        var parts: [String] = []
        if let package, !package.displayVersion.isEmpty {
            var version = "Version \(package.displayVersion)"
            if let build = package.build, !build.isEmpty, build != package.displayVersion {
                version += " (\(build))"
            }
            parts.append(version)
        }
        parts.append(size(of: file))
        return parts.joined(separator: " · ")
    }

    private func reload() {
        let directory = AppModel.downloadsDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        files = items
            .filter { $0.pathExtension == "ipa" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a > b
            }
        packages = packages.filter { files.contains($0.key) }
    }

    private func deleteAll() {
        for file in files { try? FileManager.default.removeItem(at: file) }
        ConsoleLog.shared.add("Deleted \(files.count) downloaded IPAs")
        reload()
    }

    private func loadPackage(_ file: URL) async {
        guard packages[file] == nil else { return }
        if let package = try? await StoreCore.shared.call(
            "packageInfo", ["path": file.path(percentEncoded: false)], as: DownloadedPackage.self) {
            packages[file] = package
        }
    }

    private func size(of file: URL) -> String {
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func install(_ file: URL) {
        Task {
            do {
                let package: DownloadedPackage
                if let known = packages[file] {
                    package = known
                } else {
                    package = try await StoreCore.shared.call(
                        "packageInfo", ["path": file.path(percentEncoded: false)], as: DownloadedPackage.self)
                }
                try InstallServer.shared.install(
                    ipa: file, bundleID: package.bundleId, version: package.displayVersion,
                    title: package.name.isEmpty ? package.bundleId : package.name)
            } catch {
                installError = error.localizedDescription
            }
        }
    }
}
