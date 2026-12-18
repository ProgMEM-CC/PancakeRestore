import SwiftUI

// The search tab, styled after the App Store: a grey rounded search field,
// result rows with a GET pill, and a pushed product page for the chosen app.
@MainActor
struct DowngradeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var manualVersionID = ""

    var body: some View {
        NavigationStack {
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

                Section {
                    SearchField(
                        text: $model.query,
                        placeholder: "App name, App Store link or ID",
                        onSubmit: { Task { await model.submitQuery() } }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                    HStack {
                        SearchPasteButton()
                        Picker("Store region", selection: $model.region) {
                            ForEach(StoreRegion.all) { region in
                                Text(region.name).tag(region.code)
                            }
                        }
                        .pickerStyle(.navigationLink)
                    }
                } footer: {
                    Text("Search by name, or paste an App Store link, app ID or bundle ID. Downloads always use your Apple ID's own region.")
                }

                if model.searching {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching…")
                        }
                    }
                }

                if let error = model.searchError {
                    Section { Text(error).foregroundStyle(.red) }
                }

                if model.selected == nil {
                    if !model.searchResults.isEmpty {
                        Section("Results") {
                            ForEach(model.searchResults) { app in
                                appButton(app)
                            }
                        }
                    } else {
                        librarySections
                    }
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .readableWidth()
            .navigationDestination(isPresented: Binding(
                get: { model.selected != nil },
                set: { if !$0 { model.closeApp() } }
            )) {
                AppDetailView()
            }
            .onChange(of: model.region) { _ in
                if !model.searchResults.isEmpty {
                    Task { await model.submitQuery() }
                }
            }
            .navigationTitle("Search")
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
        }
    }

    // A search result row, App Store style: icon, name, developer and a GET
    // (or price) pill on the right.
    private func appButton(_ app: AppSummary) -> some View {
        Button {
            model.choose(app)
        } label: {
            HStack(spacing: 12) {
                AppIcon(url: app.artworkURL, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title)
                        .font(.body)
                        .lineLimit(1)
                    Text(app.developer.isEmpty ? app.bundleId : app.developer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                StorePillButton(title: app.isFreeApp ? "GET" : (app.price.isEmpty ? "GET" : app.price)) {
                    model.choose(app)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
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
}

// Rounded clipboard button next to the search field.
@MainActor
private struct SearchPasteButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            if let text = UIPasteboard.general.string {
                model.query = text
                Task { await model.submitQuery() }
            }
        } label: {
            Label("Paste", systemImage: "doc.on.clipboard")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
    }
}

// The product page, styled after the App Store's app page: a large header
// with the GET/OWNED button, the version list with circular download buttons,
// and the download's progress and result as cards.
@MainActor
struct AppDetailView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirm: String?
    @State private var installError: String?
    @State private var versionFilter = ""

    private let paidMessage = "This app costs money. Get it once from the App Store with this Apple ID; PancakeRestore never buys paid apps."

    var body: some View {
        Group {
            if let summary = model.selected {
                detail(summary)
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let summary = model.selected {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        model.toggleFavourite(summary)
                    } label: {
                        Label(
                            model.isFavourite(summary) ? "Remove from Favourites" : "Add to Favourites",
                            systemImage: model.isFavourite(summary) ? "star.fill" : "star"
                        )
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.yellow)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func detail(_ summary: AppSummary) -> some View {
        ScrollViewReader { proxy in
            List {
                productSection(summary)

                if model.loadingVersions {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Fetching versions…")
                        }
                    }
                }

                if let app = model.app, !model.versionIDs.isEmpty {
                    versionsSection(app: app, proxy: proxy)
                }

                if model.downloading != nil {
                    downloadSection
                }

                if let package = model.lastDownload {
                    readySection(package)
                }

                if let error = model.downloadError {
                    Section { Text(error).foregroundStyle(.red) }
                }

                Section {
                    Button {
                        model.manualApp = summary
                    } label: {
                        Label("Enter a version ID manually", systemImage: "number")
                    }
                    .disabled(model.downloading != nil)
                } footer: {
                    MadeByFooter()
                }
            }
            .readableWidth()
        }
        .navigationTitle(summary.title)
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
        .alert("Can't get this app", isPresented: Binding(get: { model.licenceError != nil }, set: { if !$0 { model.licenceError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.licenceError ?? "")
        }
    }

    // The product header: large icon, name, developer and the GET / OWNED
    // button, like the top of an App Store app page.
    private func productSection(_ summary: AppSummary) -> some View {
        Section {
            HStack(alignment: .center, spacing: 14) {
                AppIcon(url: summary.artworkURL, size: 84)
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(2)
                    Text(summary.developer.isEmpty ? summary.bundleId : summary.developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if case .owned? = model.licenceState {
                        Label("Owned by this Apple ID", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                licenceButton(summary)
            }
            .padding(.vertical, 6)
        } footer: {
            licenceHint(summary)
        }
    }

    @ViewBuilder
    private func licenceButton(_ summary: AppSummary) -> some View {
        switch model.licenceState {
        case .owned?:
            StorePillButton(title: "OWNED", filled: false) {
                Task { await model.open(summary, source: model.openedSource) }
            }
        case .needed(let free)?:
            if model.acquiringLicence {
                StorePillProgress()
            } else if free {
                StorePillButton(title: "GET") {
                    Task { await model.getLicence() }
                }
            } else {
                StorePillButton(title: summary.price.isEmpty ? "PAID" : summary.price) {
                    model.licenceError = paidMessage
                }
            }
        case nil:
            StorePillProgress()
        }
    }

    @ViewBuilder
    private func licenceHint(_ summary: AppSummary) -> some View {
        switch model.licenceState {
        case .needed(true)?:
            Text("This Apple ID has never downloaded \(summary.title). Tap GET to get it with your Apple ID, like the App Store's Get button. The version list loads right after, and downgrading carries on from there.")
        case .needed(false)?:
            Text(paidMessage)
        default:
            Text("Pick a version below to download and install it.")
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

    // A version row: number and release date on the left, the App Store's
    // circular download button (or live progress ring) on the right.
    private func versionRow(id: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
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
                Text("Latest")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if model.downloading == id {
                ActiveDownloadRing { model.cancelDownload() }
            } else {
                CircleDownloadButton(state: .idle) {
                    confirm = id
                }
                .disabled(model.downloading != nil)
            }
        }
        .padding(.vertical, 2)
    }

    private var downloadSection: some View {
        Section("Downloading") {
            ProgressCard(kind: .download)
            Button("Cancel", role: .destructive) { model.cancelDownload() }
        }
    }

    @ViewBuilder
    private func readySection(_ package: DownloadedPackage) -> some View {
        Section("Ready to install") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(package.name) \(package.displayVersion)")
                        .font(.subheadline.weight(.medium))
                    Text("Downloaded, licence written in")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                StorePillButton(title: "INSTALL", systemImage: "arrow.down.app") {
                    install(package)
                }
            }
            ShareLink(item: URL(filePath: package.path)) {
                Label("Share IPA", systemImage: "square.and.arrow.up")
            }
            Text("After installing, turn off Settings › App Store › App Updates, or iOS may update it back.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func install(_ package: DownloadedPackage) {
        do {
            try InstallServer.shared.install(
                ipa: URL(filePath: package.path),
                bundleID: package.bundleId,
                version: package.displayVersion,
                title: package.name)
        } catch {
            installError = error.localizedDescription
        }
    }
}
