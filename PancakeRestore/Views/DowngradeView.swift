import SwiftUI

@MainActor
struct DowngradeView: View {
    @Environment(AppModel.self) private var model
    @State private var confirm: String?
    @State private var installError: String?
    @State private var versionFilter = ""

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        HStack {
                            TextField("App Store link, app ID or bundle ID", text: $model.query)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .onSubmit { Task { await model.search() } }
                            Button("Paste", systemImage: "doc.on.clipboard") {
                                if let text = UIPasteboard.general.string {
                                    model.query = text
                                    Task { await model.search() }
                                }
                            }
                            .labelStyle(.iconOnly)
                        }
                    } footer: {
                        Text("In the App Store, tap Share on an app, then Copy Link.")
                    }

                    if model.loadingVersions {
                        Section { HStack { ProgressView(); Text("Fetching versions…") } }
                    }

                    if let error = model.searchError {
                        Section { Text(error).foregroundStyle(.red) }
                    }

                    if model.downloading != nil || model.downloadError != nil || model.lastDownload != nil {
                        downloadSection
                    }

                    if let app = model.app {
                        versionsSection(app: app, proxy: proxy)
                    }
                    Section {
                    } footer: {
                        MadeByFooter()
                    }
                }
            }
            .navigationTitle("Downgrade")
            .confirmationDialog("Download this version?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible) {
                if let id = confirm {
                    Button("Download \(model.details[id]?.displayVersion ?? id)") {
                        Task { await model.download(versionID: id) }
                    }
                }
            }
            .alert("Install failed", isPresented: Binding(get: { installError != nil }, set: { if !$0 { installError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(installError ?? "")
            }
        }
    }

    @ViewBuilder
    private func versionsSection(app: StoreApp, proxy: ScrollViewProxy) -> some View {
        Section {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a version, e.g. 2.563", text: $versionFilter)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                if !model.knownYears.isEmpty {
                    Menu {
                        ForEach(model.knownYears, id: \.self) { year in
                            Button(String(year)) {
                                versionFilter = ""
                                if let id = model.firstVersion(in: year) {
                                    withAnimation { proxy.scrollTo(id, anchor: .top) }
                                }
                            }
                        }
                    } label: {
                        Label("Year", systemImage: "calendar")
                    }
                }
            }
            ForEach(filteredVersions, id: \.self) { id in
                versionRow(id: id, app: app)
                    .id(id)
                    .onAppear { model.rowAppeared(id) }
                    .onDisappear { model.rowDisappeared(id) }
            }
        } header: {
            Text("\(app.name.isEmpty ? app.bundleId : app.name) — \(model.versionIDs.count) versions")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !versionFilter.isEmpty {
                    Text("Only versions whose numbers have loaded can be found. Scroll to load more, or turn on Quick version history in Settings.")
                }
                Text("Uninstall the app first, or offload it in Settings › General › iPhone Storage to keep its data.")
            }
        }
    }

    private var filteredVersions: [String] {
        let needle = versionFilter.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return model.versionIDs }
        return model.versionIDs.filter { id in
            id.contains(needle) || (model.details[id]?.displayVersion.contains(needle) ?? false)
        }
    }

    private func versionRow(id: String, app: StoreApp) -> some View {
        Button {
            confirm = id
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    if let info = model.details[id] {
                        Text(info.displayVersion).font(.body.monospacedDigit())
                        if let date = info.date {
                            Text(date, format: .dateTime.year().month().day())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Version ID \(id)").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if id == model.latestVersionID {
                    Text("Latest").font(.caption).foregroundStyle(.secondary)
                }
                if model.downloading == id {
                    Text(model.progress.percentText ?? "…")
                        .font(.callout.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
        }
        .disabled(model.downloading != nil)
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var downloadSection: some View {
        Section("Download") {
            if model.downloading != nil {
                ProgressCard(progress: model.progress, bytesPerSecond: model.bytesPerSecond)
                Button("Cancel", role: .destructive) { model.cancelDownload() }
            }

            if let error = model.downloadError {
                Text(error).foregroundStyle(.red)
            }

            if let package = model.lastDownload {
                let url = URL(filePath: package.path)
                Text("\(package.name) \(package.displayVersion) is ready.")
                Button("Install", systemImage: "arrow.down.app") {
                    do {
                        try InstallServer.shared.install(ipa: url, bundleID: package.bundleId, version: package.displayVersion, title: package.name)
                    } catch {
                        installError = error.localizedDescription
                    }
                }
                ShareLink(item: url) { Label("Share IPA", systemImage: "square.and.arrow.up") }
            }
        }
    }
}
