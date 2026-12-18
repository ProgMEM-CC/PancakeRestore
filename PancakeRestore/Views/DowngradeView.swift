import SwiftUI

@MainActor
struct DowngradeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var confirm: String?
    @State private var installError: String?
    @State private var versionFilter = ""
    @State private var manualVersionID = ""

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if updates.showBanner, let release = updates.available {
                        Section {
                            Link(destination: release.htmlURL) {
                                Label("PancakeRestore \(release.version) is available", systemImage: "arrow.down.circle")
                            }
                            Button("Not now") { updates.dismiss() }
                        } footer: {
                            Text("You have \(UpdateChecker.currentVersion). If you added the PancakeRestore source to AltStore or SideStore, update from there.")
                        }
                    }

                    searchSection

                    Section {
                        Toggle("Get licence for free apps", isOn: $model.acquireLicense)
                    } footer: {
                        Text("If your Apple ID has never downloaded a free app, PancakeRestore gets it first, like the App Store's Get button. Paid apps are never bought.")
                    }

                    if model.searching || model.loadingVersions {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(model.loadingVersions ? "Fetching versions…" : "Searching…")
                            }
                        }
                    }

                    if let error = model.searchError {
                        Section { Text(error).foregroundStyle(.red) }
                    }

                    if model.downloading != nil || model.downloadError != nil || model.lastDownload != nil {
                        downloadSection
                    }

                    if let selected = model.selected {
                        appHeader(selected)
                        if let app = model.app, !model.versionIDs.isEmpty {
                            versionsSection(app: app, proxy: proxy)
                        }
                    } else if !model.searchResults.isEmpty {
                        Section("Results") {
                            ForEach(model.searchResults) { app in
                                appButton(app)
                            }
                        }
                    } else {
                        librarySections
                    }

                    Section {
                    } footer: {
                        MadeByFooter()
                    }
                }
                .readableWidth()
                .onChange(of: model.region) { _ in
                    if !model.searchResults.isEmpty {
                        Task { await model.submitQuery() }
                    }
                }
            }
            .navigationTitle("Downgrade")
            .alert(
                "Load versions",
                isPresented: Binding(get: { model.pendingApp != nil }, set: { if !$0 { model.pendingApp = nil } }),
                presenting: model.pendingApp
            ) { app in
                Button("Use version server") { Task { await model.open(app, source: .server) } }
                Button("Ask Apple") { Task { await model.open(app, source: .apple) } }
                Button("Enter version ID manually") { Task { await model.open(app, source: .manual) } }
                Button("Cancel", role: .cancel) {}
            } message: { app in
                Text("How should PancakeRestore get the versions of \(app.title)? The version server (bilin.eu.org) fills in every version number at once. Asking Apple is slower but uses nothing else.")
            }
            .alert(
                "Enter version ID",
                isPresented: Binding(get: { model.manualApp != nil }, set: { if !$0 { model.manualApp = nil } }),
                presenting: model.manualApp
            ) { app in
                TextField("e.g. 863208447", text: $manualVersionID)
                    .keyboardType(.numberPad)
                Button("Download") {
                    let id = manualVersionID
                    manualVersionID = ""
                    Task { await model.downloadManually(app, versionID: id) }
                }
                Button("Cancel", role: .cancel) { manualVersionID = "" }
            } message: { app in
                Text("Type the version ID of the \(app.title) version you want.")
            }
            .alert(
                "Download this version?",
                isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                presenting: confirm
            ) { id in
                Button("Download \(model.details[id]?.displayVersion ?? id)") {
                    Task { await model.download(versionID: id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { id in
                if let date = model.details[id]?.date {
                    Text("Released \(date.formatted(date: .long, time: .omitted)).")
                }
            }
            .alert("Install failed", isPresented: Binding(get: { installError != nil }, set: { if !$0 { installError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(installError ?? "")
            }
        }
    }

    private var searchSection: some View {
        Section {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("App name, App Store link or ID", text: $model.query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { Task { await model.submitQuery() } }
                if !model.query.isEmpty {
                    Button { model.clearSearch() } label: { Label("Clear", systemImage: "xmark.circle.fill") }
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                }
                Button {
                    if let text = UIPasteboard.general.string {
                        model.query = text
                        Task { await model.submitQuery() }
                    }
                } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            Picker("Store region", selection: $model.region) {
                ForEach(StoreRegion.all) { region in
                    Text(region.name).tag(region.code)
                }
            }
            .pickerStyle(.navigationLink)
        } footer: {
            Text("Search by name, or paste an App Store link, app ID or bundle ID. Downloads always use your Apple ID's own region.")
        }
    }

    private func appButton(_ app: AppSummary) -> some View {
        Button {
            model.choose(app)
        } label: {
            AppRow(app: app)
        }
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var librarySections: some View {
        if !model.favourites.isEmpty {
            Section("Favourites") {
                ForEach(model.favourites) { app in
                    appButton(app)
                }
                .onDelete { offsets in
                    let removed = offsets.map { model.favourites[$0] }
                    removed.forEach { model.toggleFavourite($0) }
                }
            }
        }

        if !model.recents.isEmpty {
            Section {
                ForEach(model.recents) { app in
                    appButton(app)
                }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer()
                    Button("Clear") { model.clearRecents() }
                        .font(.caption)
                        .textCase(nil)
                        .buttonStyle(.borderless)
                }
            }
        }

        if model.favourites.isEmpty && model.recents.isEmpty {
            Section {
                Text("Search for an app to get started. Tap the star on an app to keep it here.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func appHeader(_ app: AppSummary) -> some View {
        Section {
            HStack(spacing: 12) {
                AppIcon(url: app.artworkURL, size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(app.developer.isEmpty ? app.bundleId : app.developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    model.toggleFavourite(app)
                } label: { Label(model.isFavourite(app) ? "Remove from Favourites" : "Add to Favourites", systemImage: model.isFavourite(app) ? "star.fill" : "star") }
                .labelStyle(.iconOnly)
                .foregroundStyle(.yellow)
                .buttonStyle(.borderless)
                Button { model.closeApp() } label: { Label("Close", systemImage: "xmark.circle.fill") }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.borderless)
            }
            Button {
                model.manualApp = app
            } label: { Label("Enter a version ID manually", systemImage: "number") }
            .disabled(model.downloading != nil)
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
                versionRow(id: id)
                    .id(id)
                    .onAppear { model.rowAppeared(id) }
                    .onDisappear { model.rowDisappeared(id) }
            }
        } header: {
            Text("\(model.versionIDs.count) versions")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !versionFilter.isEmpty {
                    Text("Only versions whose numbers have loaded can be found. Scroll to load more, or reopen the app and choose the version server.")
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

    private func versionRow(id: String) -> some View {
        Button {
            confirm = id
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    if let info = model.details[id] {
                        Text(info.displayVersion).font(.body.monospacedDigit())
                        if let date = info.date {
                            Text(date, format: .dateTime.year().month().day())
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                Button {
                    do {
                        try InstallServer.shared.install(ipa: url, bundleID: package.bundleId, version: package.displayVersion, title: package.name)
                    } catch {
                        installError = error.localizedDescription
                    }
                } label: { Label("Install", systemImage: "arrow.down.app") }
                ShareLink(item: url) { Label("Share IPA", systemImage: "square.and.arrow.up") }
                Text("After installing, turn off Settings › App Store › App Updates, or iOS may update it back.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
