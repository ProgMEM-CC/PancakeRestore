import SwiftUI

// The search tab, styled after the App Store: a white page, a grey rounded
// search field, result rows with a GET pill, and a pushed product page for
// the chosen app. Tapping a result opens the product page directly; there are
// no prompts along the way.
@MainActor
struct DowngradeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    SearchField(
                        text: $model.query,
                        placeholder: "App name, App Store link or ID",
                        onSubmit: { Task { await model.submitQuery() } },
                        showsPasteButton: true
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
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
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                } header: {
                    Text("Store")
                } footer: {
                    Text("Apps are searched in this region's store. Downloads always use your Apple ID's own region.")
                }
                .listRowSeparator(.hidden)

                if model.searching {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching…")
                        }
                    }
                    .listRowSeparator(.hidden)
                }

                if let error = model.searchError {
                    Section { Text(error).foregroundStyle(.red) }
                        .listRowSeparator(.hidden)
                }

                if model.selected == nil {
                    if !model.searchResults.isEmpty {
                        Section("Results") {
                            ForEach(model.searchResults) { app in
                                resultRow(app)
                            }
                        }
                    } else {
                        trendingSection
                        librarySections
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
            .task(id: model.region) {
                await feeds.load(.topFreeApps, region: model.region)
            }
            .navigationTitle("Search")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    StoreTrailingItems()
                }
            }
        }
    }

    // Trending searches, straight from the region's Top Free chart: the
    // chips fill the field and search, like the App Store's suggestions.
    @ViewBuilder
    private var trendingSection: some View {
        let trending = feeds.charts[.topFreeApps]?.prefix(8).map(\.summary) ?? []
        if !trending.isEmpty {
            Section("Trending Searches") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(trending) { app in
                            Button {
                                model.query = app.title
                                Task { await model.submitQuery() }
                            } label: {
                                Text(app.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Capsule().fill(Color(.systemGray5)))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.primary)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    // A search result row, App Store style: icon, name, developer and an
    // action pill on the right. Tapping the row opens the product page so
    // the description can be read; the pill acts on its own — GET downloads
    // the newest version right away, OPEN brings an installed app forward,
    // and a price explains that paid apps are never bought.
    private func resultRow(_ app: AppSummary) -> some View {
        ResultRow(app: app)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .alignmentGuide(.listRowSeparatorLeading) { _ in 16 + 52 + 12 }
    }

    @ViewBuilder
    private var librarySections: some View {
        if !model.favourites.isEmpty {
            Section("Favourites") {
                ForEach(model.favourites) { app in
                    resultRow(app)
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
                    resultRow(app)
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
            .listRowSeparator(.hidden)
        }
    }
}

// One search result row. The row itself opens the product page; the pill
// (GET / price / OPEN / INSTALL / progress ring) acts without navigating,
// exactly like the App Store's search list.
@MainActor
private struct ResultRow: View {
    var app: AppSummary
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            model.choose(app)
        } label: {
            HStack(spacing: 12) {
                AppIcon(url: app.artworkURL, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(app.developer.isEmpty ? app.bundleId : app.developer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                StoreActionPill(app: app)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
    }
}

// The product page, rebuilt after the App Store's app page: header with the
// GET / OPEN / cloud button, the Age | Size | Developer strip, screenshots,
// What's New with a View More Versions link into the version history, the
// description, ratings, and the Information table.
@MainActor
struct AppDetailView: View {
    @EnvironmentObject private var model: AppModel
    @State private var installError: String?
    @State private var descriptionExpanded = false
    @State private var whatsNewExpanded = false
    @State private var installed = false
    @State private var screenshotIndex: Int?

    private let paidMessage = "This app costs money. Get it once from the App Store with this Apple ID; PancakeRestore never buys paid apps."

    var body: some View {
        Group {
            if let summary = model.selected {
                detail(summary)
            } else {
                ProgressView()
            }
        }
        .task(id: model.selected?.id) {
            installed = model.selected.map { InstalledApps.isInstalled($0.bundleId) } ?? false
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let summary = model.selected {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if let link = shareLink(summary) {
                        ShareLink(item: link) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .labelStyle(.iconOnly)
                        }
                    }
                }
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

    // The App Store's share button: shares the app's store page.
    private func shareLink(_ summary: AppSummary) -> URL? {
        if let store = model.productInfo?.storeURL { return store }
        guard summary.id != 0 else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(summary.id)")
    }

    @ViewBuilder
    private func detail(_ summary: AppSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Preview")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                header(summary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                AppStoreDivider()

                ProductInfoStrip(entries: stripEntries, redacted: model.productInfo == nil)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                AppStoreDivider()

                if model.downloading != nil {
                    downloadCard
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    AppStoreDivider()
                }

                if let error = model.searchError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    AppStoreDivider()
                }

                if let info = model.productInfo, !info.screenshots.isEmpty {
                    ScreenshotCarousel(screenshots: info.screenshots, compact: UIDevice.current.userInterfaceIdiom == .pad) { index in
                        screenshotIndex = index
                    }
                    .padding(.vertical, 10)
                    AppStoreDivider()
                }

                whatsNewSection(summary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                AppStoreDivider()

                if let info = model.productInfo, !info.description.isEmpty {
                    descriptionSection(info)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    AppStoreDivider()
                }

                if let info = model.productInfo, let rating = info.rating {
                    ratingsSection(info, rating: rating)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    AppStoreDivider()
                }

                if !model.moreByDeveloper.isEmpty {
                    moreByDeveloperSection
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    AppStoreDivider()
                }

                if let info = model.productInfo {
                    informationSection(info)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }

                if let package = model.lastDownload, model.downloading == nil {
                    readySection(package)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }

                if let error = model.downloadError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }

                MadeByFooter()
                    .padding(.vertical, 18)
            }
        }
        .background(Color(.systemBackground))
        .readableWidth(background: Color(.systemBackground))
        .refreshable { await model.refreshCurrentApp() }
        .navigationTitle(summary.title)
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
        .fullScreenCover(
            isPresented: Binding(
                get: { screenshotIndex != nil },
                set: { if !$0 { screenshotIndex = nil } }
            )
        ) {
            ScreenshotViewer(
                screenshots: model.productInfo?.screenshots ?? [],
                startIndex: screenshotIndex ?? 0)
        }
    }

    // "More by …": the developer's other apps, the way the App Store shows
    // them under the ratings. Each card opens that app's product page.
    @ViewBuilder
    private var moreByDeveloperSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            StoreSectionTitle(
                title: "More by \(model.productInfo?.developer.isEmpty == false ? model.productInfo!.developer : "This Developer")")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(model.moreByDeveloper) { app in
                        MiniAppCard(app: app)
                    }
                }
            }
        }
    }

    // The product header: large icon, name, category and the App Store's
    // GET / OPEN / cloud / price button.
    private func header(_ summary: AppSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                AppIcon(url: model.productInfo?.artwork ?? summary.artworkURL, size: 90)
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(2)
                    Text(subtitle(summary))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 8)
                headerButton(summary)
            }
            Text(headerHint(summary))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func subtitle(_ summary: AppSummary) -> String {
        if let category = model.productInfo?.category, !category.isEmpty {
            return model.productInfo?.developer.isEmpty == false
                ? "\(category) · \(model.productInfo!.developer)"
                : category
        }
        return summary.developer.isEmpty ? summary.bundleId : summary.developer
    }

    // The header pill, following the App Store exactly: GET shows up right
    // away (the licence check runs in the background and upgrades it to the
    // cloud icon when the Apple ID turns out to own the app), the cloud icon
    // downloads for owned apps, OPEN brings an installed app forward, INSTALL
    // offers the finished IPA, and the ring with a stop square replaces the
    // button while the download runs.
    @ViewBuilder
    private func headerButton(_ summary: AppSummary) -> some View {
        if model.downloading != nil {
            HeaderDownloadRing { model.cancelDownload() }
        } else if let package = model.lastDownload, package.bundleId == summary.bundleId {
            StorePillButton(title: "INSTALL", systemImage: "arrow.down.app") {
                install(package)
            }
        } else if installed {
            StorePillButton(title: "OPEN", filled: false) {
                InstalledApps.openApp(summary.bundleId)
            }
        } else if model.acquiringLicence {
            StorePillProgress()
        } else if summary.isFreeApp {
            StorePillButton(title: "GET") {
                Task { await model.getLicence() }
            }
        } else {
            // Paid apps are never bought; the price button explains why.
            if case .owned? = model.licenceState {
                CloudDownloadButton { Task { await model.downloadLatest() } }
            } else {
                let price = model.productInfo?.price ?? summary.price
                StorePillButton(title: price.isEmpty ? "PAID" : price) {
                    model.licenceError = paidMessage
                }
            }
        }
    }

    private func headerHint(_ summary: AppSummary) -> String {
        switch model.licenceState {
        case .needed(true)?:
            if model.versionServer == .community {
                // Community mode skips Apple's licence check, so ownership is
                // unknown here; the button behaves the same either way.
                return "Tap GET to download the newest version of \(summary.title). View More Versions lists every older release."
            }
            return "This Apple ID has never downloaded \(summary.title). Tap GET to get it, like the App Store's Get button, and the newest version downloads right away."
        case .needed(false)?:
            return paidMessage
        case .owned?:
            return installed
                ? "\(summary.title) is installed on this iPhone. The version history below still downloads any older release."
                : "This Apple ID owns \(summary.title). The cloud button downloads the newest version; View More Versions has every older release."
        case nil:
            return model.loadingVersions || model.loadingProductInfo
                ? "Loading the App Store page…"
                : "Loading…"
        }
    }

    private var stripEntries: [(label: String, value: String)] {
        if let info = model.productInfo {
            return [
                ("AGE", info.ageRating.isEmpty ? "4+" : info.ageRating),
                ("SIZE", info.sizeText.isEmpty ? "—" : info.sizeText),
                ("DEVELOPER", info.developer.isEmpty ? "—" : info.developer),
            ]
        }
        return [("AGE", " "), ("SIZE", " "), ("DEVELOPER", " ")]
    }

    // What's New, followed by the App Store-style link into the full version
    // history, where every release gets its own download button.
    @ViewBuilder
    private func whatsNewSection(_ summary: AppSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StoreSectionTitle(title: "What's New", trailing: whatsNewVersion)

            if let info = model.productInfo, !info.whatsNew.isEmpty {
                if let date = info.currentVersionDate {
                    Text(date, format: .dateTime.year().month().day())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(info.whatsNew)
                    .font(.subheadline)
                    .lineLimit(whatsNewExpanded ? nil : 4)
                Button(whatsNewExpanded ? "less" : "more") {
                    withAnimation { whatsNewExpanded.toggle() }
                }
                .font(.subheadline)
                .foregroundStyle(Color.blue)
                .buttonStyle(.plain)
            } else if !model.loadingProductInfo {
                Text("Apple hasn't published release notes for the current version.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            versionHistoryLink(summary)
        }
    }

    private var whatsNewVersion: String? {
        if let version = model.productInfo?.currentVersion, !version.isEmpty {
            return "Version \(version)"
        }
        if let latest = model.details[model.latestVersionID]?.displayVersion, !latest.isEmpty {
            return "Version \(latest)"
        }
        return nil
    }

    // "View More Versions": the door to the downgrade list. It appears as
    // soon as a version list exists — the community server fills it in
    // seconds, even before Apple's official list has answered — and every
    // release inside gets its own download button.
    @ViewBuilder
    private func versionHistoryLink(_ summary: AppSummary) -> some View {
        if let error = model.searchError, model.versionIDs.isEmpty {
            Text("Versions couldn't load: \(error)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if case .needed(let free)? = model.licenceState, model.versionIDs.isEmpty {
            Text(free
                 ? "Older versions appear here after you tap GET."
                 : "Older versions can't be listed for paid apps this Apple ID doesn't own.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if model.loadingVersions, model.versionIDs.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Fetching versions…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if model.app != nil {
            NavigationLink {
                VersionHistoryView()
            } label: {
                HStack(spacing: 4) {
                    Text("View More Versions")
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(Color.blue)
            }
            .buttonStyle(.plain)
        }
    }

    private func descriptionSection(_ info: AppDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StoreSectionTitle(title: "Description")
            Text(info.description)
                .font(.subheadline)
                .lineLimit(descriptionExpanded ? nil : 4)
            Button(descriptionExpanded ? "less" : "more") {
                withAnimation { descriptionExpanded.toggle() }
            }
            .font(.subheadline)
            .foregroundStyle(Color.blue)
            .buttonStyle(.plain)
        }
    }

    private func ratingsSection(_ info: AppDetails, rating: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StoreSectionTitle(title: "Ratings & Reviews")
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(String(format: "%.1f", rating))
                    .font(.system(size: 40, weight: .bold))
                    .monospacedDigit()
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 2) {
                        ForEach(0..<5) { index in
                            Image(systemName: index < Int(rating.rounded()) ? "star.fill" : "star")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.blue)
                        }
                    }
                    if let count = info.ratingCount {
                        Text("\(count) Ratings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func informationSection(_ info: AppDetails) -> some View {
        let rows = infoRows(info)
        return VStack(alignment: .leading, spacing: 0) {
            StoreSectionTitle(title: "Information")
                .padding(.bottom, 8)

            ForEach(rows.indices, id: \.self) { index in
                ProductInfoRow(label: rows[index].label, value: rows[index].value)
                if index < rows.count - 1 {
                    Divider()
                }
            }
        }
    }

    private func infoRows(_ info: AppDetails) -> [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if !info.sizeText.isEmpty { rows.append(("Size", info.sizeText)) }
        if let date = info.currentVersionDate {
            rows.append(("Updated", date.formatted(date: .abbreviated, time: .omitted)))
        }
        if !info.category.isEmpty { rows.append(("Category", info.category)) }
        if !info.minimumOS.isEmpty { rows.append(("Compatibility", "iOS \(info.minimumOS) or later")) }
        if !info.ageRating.isEmpty { rows.append(("Age Rating", info.ageRating)) }
        if !info.languages.isEmpty { rows.append(("Languages", info.languages.prefix(6).joined(separator: ", ") + (info.languages.count > 6 ? " +\(info.languages.count - 6) more" : ""))) }
        rows.append(("Price", info.price.isEmpty ? "Free" : info.price))
        if !info.developer.isEmpty { rows.append(("Seller", info.developer)) }
        if !info.copyright.isEmpty { rows.append(("Copyright", info.copyright)) }
        return rows.map { (label: $0.0, value: $0.1) }
    }

    private var downloadCard: some View {
        HStack(spacing: 14) {
            ProgressCard(kind: .download)
        }
    }

    @ViewBuilder
    private func readySection(_ package: DownloadedPackage) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            StoreSectionTitle(title: "Ready to install")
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
            .font(.subheadline)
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

// The full version list, opened with View More Versions: every release with
// its date and the App Store's circular download button, a version filter,
// and the year jump menu. This is where the downgrade options live.
@MainActor
struct VersionHistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var versionFilter = ""
    @State private var manualVersionID = ""

    var body: some View {
        Group {
            if let summary = model.selected {
                history(summary)
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("Version History")
    }

    @ViewBuilder
    private func history(_ summary: AppSummary) -> some View {
        ScrollViewReader { proxy in
            List {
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
                } footer: {
                    Text("Tap a version's arrow to download it. Uninstall the app first, or offload it in Settings › General › iPhone Storage to keep its data.")
                }
                .listRowSeparator(.hidden)

                if let app = model.app, !model.versionIDs.isEmpty {
                    Section {
                        ForEach(filteredVersions, id: \.self) { id in
                            versionRow(id: id)
                                .id(id)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 16 }
                        }
                    } header: {
                        Text("\(model.versionIDs.count) versions" + (model.versionsFromCommunity ? " · version server" : ""))
                    } footer: {
                        if !versionFilter.isEmpty {
                            Text("Only loaded versions can be found. Pull down on the app page to refresh, or enter a version ID below.")
                        }
                    }
                } else if model.loadingVersions {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Fetching versions…")
                        }
                    }
                }

                Section {
                    Button {
                        model.manualApp = summary
                    } label: {
                        Label("Enter a version ID manually", systemImage: "number")
                    }
                    .disabled(model.downloading != nil)
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .background(Color(.systemBackground))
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
        .alert("Can't get this app", isPresented: Binding(get: { model.licenceError != nil }, set: { if !$0 { model.licenceError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.licenceError ?? "")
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
    // circular download button (or live progress ring) on the right. Tapping
    // the arrow starts the download right away, like the App Store does.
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
                    Task { await model.download(versionID: id) }
                }
                .disabled(model.downloading != nil)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button {
                UIPasteboard.general.string = id
            } label: {
                Label("Copy Version ID", systemImage: "number")
            }
            if let display = model.details[id]?.displayVersion, !display.isEmpty {
                Button {
                    UIPasteboard.general.string = display
                } label: {
                    Label("Copy Version Number", systemImage: "doc.on.doc")
                }
            }
        }
    }
}
