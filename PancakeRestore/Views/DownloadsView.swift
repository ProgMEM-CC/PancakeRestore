import SwiftUI

@MainActor
struct DownloadsView: View {
    @State private var files: [URL] = []
    @State private var installError: String?

    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty {
                    ContentUnavailableView("No downloads", systemImage: "tray",
                                           description: Text("IPAs you download appear here and in the Files app under PancakeRestore › IPAs."))
                }
                ForEach(files, id: \.self) { file in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(file.deletingPathExtension().lastPathComponent).font(.body)
                        Text(size(of: file)).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Install", systemImage: "arrow.down.app") { install(file) }
                            Spacer()
                            ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") }
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { offsets in
                    for index in offsets { try? FileManager.default.removeItem(at: files[index]) }
                    reload()
                }

                if let serving = InstallServer.shared.serving {
                    Section {
                        Text("Serving \(serving.lastPathComponent) to the installer: \(ByteCountFormatter.string(fromByteCount: InstallServer.shared.bytesSent, countStyle: .file)) sent.")
                        Button("Stop", role: .destructive) { InstallServer.shared.stop() }
                    } footer: {
                        Text("Keep PancakeRestore open until the app finishes installing.")
                    }
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .navigationTitle("Downloads")
            .onAppear(perform: reload)
            .refreshable { reload() }
            .alert("Install failed", isPresented: Binding(get: { installError != nil }, set: { if !$0 { installError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(installError ?? "")
            }
        }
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
    }

    private func size(of file: URL) -> String {
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func install(_ file: URL) {
        Task {
            do {
                let info = try await StoreCore.shared.call(
                    "packageInfo", ["path": file.path(percentEncoded: false)], as: DownloadedPackage.self)
                try InstallServer.shared.install(
                    ipa: file, bundleID: info.bundleId, version: info.displayVersion,
                    title: info.name.isEmpty ? info.bundleId : info.name)
            } catch {
                installError = error.localizedDescription
            }
        }
    }
}
