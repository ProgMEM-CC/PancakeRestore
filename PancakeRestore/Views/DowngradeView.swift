import SwiftUI

// The search tab, rebuilt after the App Store's Search page: a grey rounded
// search field, live suggestions while typing, store-style result rows with
// ratings and screenshots, and a landing page with Suggested apps and the
// Browse category grid. Tapping anything opens the pushed product page; the
// Get pill acts on its own without navigating.
@MainActor
struct DowngradeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared

    var body: some View {
        NavigationStack {
            searchPage
                .storeChrome()
                .navigationDestination(isPresented: Binding(
                    get: { model.selected != nil },
                    set: { if !$0 { model.closeApp() } }
                )) {
                    AppDetailView()
                }
                .navigationDestination(for: BrowseCard.self) { card in
                    ChartListView(
                        title: card.title, free: card.free, paid: card.paid,
                        chips: [], embedded: true)
                }
        }
    }

    private var searchPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SearchField(
                    text: $model.query,
                    placeholder: "Games, Apps, Stories and More",
                    onSubmit: { Task { await model.submitQuery() } },
                    showsPasteButton: true
                )
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .onChange(of: model.query) { _ in model.suggest() }

                if model.searching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Searching…")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                }

                if let error = model.searchError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }

                if model.selected == nil {
                    if !model.searchResults.isEmpty {
                        resultsSection
                    } else if !model.suggestions.isEmpty {
                        suggestionsSection
                    } else if !model.query.isEmpty {
                        // A query with nothing yet: keep the field focused
                        // state quiet instead of flashing the landing page.
                        EmptyView()
                    } else {
                        landingPage
                    }
                }

                MadeByFooter()
                    .padding(.top, 24)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .readableWidth(background: Color(.systemBackground))
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.region) {
            await feeds.load(.topFreeApps, region: model.region)
        }
        .onChange(of: model.region) { _ in
            // The region is changed in Settings; re-run an open search so the
            // results match the region shown.
            if !model.searchResults.isEmpty {
                Task { await model.submitQuery() }
            }
        }
    }

    // MARK: Landing page (Suggested + Browse + Favourites)

    @ViewBuilder
    private var landingPage: some View {
        suggestedSection
        browseSection
        if !model.favourites.isEmpty {
            favouritesStrip
        }
    }

    @ViewBuilder
    private var suggestedSection: some View {
        let suggested = feeds.charts[.topFreeApps]?.prefix(3).map(\.summary) ?? []
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("Suggested")
                    .font(.title2.weight(.bold))
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)

            if suggested.isEmpty {
                VStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 13)
                                .fill(Color(.systemGray5))
                                .frame(width: 56, height: 56)
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(.systemGray5))
                                    .frame(width: 160, height: 12)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(.systemGray5))
                                    .frame(width: 100, height: 10)
                            }
                            Spacer()
                            Capsule()
                                .fill(Color(.systemGray5))
                                .frame(width: 64, height: 30)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .redacted(reason: .placeholder)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(suggested.enumerated()), id: \.element.id) { index, app in
                        StoreListRowContent(app: app)
                        if index < suggested.count - 1 {
                            AppStoreDivider(inset: 16 + 56 + 12)
                        }
                    }
                }
            }
        }
    }

    // The store's Browse grid: gradient category cards with a symbol, each
    // opening that category's chart.
    private var browseSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text("Browse")
                    .font(.title2.weight(.bold))
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                ForEach(BrowseCard.all) { card in
                    NavigationLink(value: card) {
                        browseCardView(card)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func browseCardView(_ card: BrowseCard) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [card.colorTop, card.colorBottom], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top) {
                    Spacer()
                    Image(systemName: card.symbol)
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.95))
                }
                Spacer()
                Text(card.title)
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
            .padding(12)
        }
        .frame(height: 120)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var favouritesStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("FAVOURITES")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(model.favourites.prefix(10)) { app in
                        MiniAppCard(app: app)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: Live suggestions while typing

    @ViewBuilder
    private var suggestionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { index, app in
                StoreListRowContent(app: app)
                if index < model.suggestions.count - 1 {
                    AppStoreDivider(inset: 16 + 56 + 12)
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: Results, styled like the store's search results

    @ViewBuilder
    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.searchResults.enumerated()), id: \.element.id) { index, app in
                StoreResultBlock(app: app)
                if index < model.searchResults.count - 1 {
                    AppStoreDivider()
                        .padding(.vertical, 12)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

// The store's standard list row: icon, name and category line on the left,
// the action pill on the right. Used by Suggested rows and live suggestions.
@MainActor
struct StoreListRowContent: View {
    var app: AppSummary
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // One tap surface for the row; the pill is a sibling button, not a
        // Button inside a Button.
        HStack(spacing: 12) {
            AppIcon(url: app.artworkURL, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(rowSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            StoreActionPill(app: app)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.light(); model.choose(app) }
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
    }

    private var rowSubtitle: String {
        if let category = app.category, !category.isEmpty { return category }
        return app.developer.isEmpty ? app.bundleId : app.developer
    }
}

// One store search result: the row, the ratings/developer/rank line under it,
// and the strip of screenshots — exactly like the App Store's results.
@MainActor
struct StoreResultBlock: View {
    var app: AppSummary
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // One tap surface for the row; the pill is a sibling button, not
            // a Button inside a Button.
            HStack(alignment: .top, spacing: 12) {
                AppIcon(url: app.artworkURL, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(rowSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                StoreActionPill(app: app)
            }
            .contentShape(Rectangle())
            .onTapGesture { Haptics.light(); model.choose(app) }

            metaRow

            if let screenshots = app.screenshots, !screenshots.isEmpty {
                ScreenshotStrip(screenshots: screenshots)
            }
        }
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
    }

    private var rowSubtitle: String {
        if let category = app.category, !category.isEmpty { return category }
        return app.developer.isEmpty ? app.bundleId : app.developer
    }

    @ViewBuilder
    private var metaRow: some View {
        if app.rating != nil || !app.developer.isEmpty || chartRank != nil {
            HStack(spacing: 8) {
                if let rating = app.rating {
                    StarsRow(rating: rating, count: app.ratingCountText)
                }
                Spacer(minLength: 8)
                if !app.developer.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        Text(app.developer)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let rank = chartRank {
                    ChartRankBadge(rank: rank.rank, category: rank.category)
                }
            }
        }
    }

    // The app's position in the charts already loaded this session, shown as
    // the store's "No. 4 Utilities" badge.
    private var chartRank: (rank: Int, category: String)? {
        guard let category = app.category, !category.isEmpty else { return nil }
        for (_, apps) in feeds.charts {
            if let index = apps.firstIndex(where: { $0.id == app.id }) {
                return (index + 1, apps[index].category.isEmpty ? category : apps[index].category)
            }
        }
        return nil
    }
}

// The product page, rebuilt after the App Store's app page: header with the
// icon, name, subtitle and the Get / Open / cloud button under it, the store's
// RATINGS | AGE RATING | CHART | DEVELOPER strip, screenshots, What's New
// with a View More Versions link into the version history, the description,
// ratings, and the Information table.
@MainActor
struct AppDetailView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared
    @ObservedObject private var ledger = InstallLedger.shared
    @State private var installError: String?
    @State private var descriptionExpanded = false
    @State private var whatsNewExpanded = false
    @State private var installed = false
    @State private var screenshotIndex: Int?

    // Installed right now: the ledger publishes the moment an install starts
    // (so OPEN appears without leaving the page), and the system-level probe
    // from .task catches apps installed outside this tool. The probe result
    // belongs to the page's own app, so it only answers for that bundle.
    private func isInstalledNow(_ bundleID: String) -> Bool {
        ledger.contains(bundleID) || (bundleID == model.selected?.bundleId && installed)
    }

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
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // Back from the Home Screen (where the app may have been
            // deleted): probe again so the header can't promise OPEN for an
            // app that's gone.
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
                    screenshotSection(info)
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
        .navigationDestination(isPresented: Binding(
            get: { model.developer != nil },
            set: { if !$0 { model.closeDeveloper() } }
        )) {
            DeveloperPageView()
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

    // The product header, exactly like the store's: the icon on the left,
    // name and subtitle beside it, and the action button under the text —
    // where the store puts its cloud icon or Get pill.
    private func header(_ summary: AppSummary) -> some View {
        HStack(alignment: .top, spacing: 14) {
            AppIcon(url: model.productInfo?.artwork ?? summary.artworkURL, size: 110)
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.title)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                Text(subtitle(summary))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                headerButton(summary)
                    .padding(.top, 6)
            }
            Spacer(minLength: 0)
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

    // The header pill, following the App Store's states exactly: GET shows up
    // right away, and once the licence check finishes an owned app gets the
    // cloud icon — free or paid — because that is what the store shows for
    // apps this Apple ID has already purchased. OPEN brings an installed app
    // forward, INSTALL offers the finished IPA, and the ring with a stop
    // square replaces the button while the download runs.
    @ViewBuilder
    private func headerButton(_ summary: AppSummary) -> some View {
        if model.downloading != nil {
            HeaderDownloadRing { model.cancelDownload() }
        } else if model.directWorking == summary.id {
            // GET (licence or newest-version lookup) is still running for
            // this app, wherever it was started: the store keeps the spinner
            // visible across page exits, and so does this page.
            StorePillProgress()
        } else if isInstalledNow(summary.bundleId) {
            // The store shows OPEN the moment an app is on the device — even
            // when a fresh IPA was just downloaded, which the Ready section
            // below still offers for installing another version on top.
            StorePillButton(title: "Open", filled: false) {
                InstalledApps.openApp(summary.bundleId)
            }
        } else if let package = model.lastDownload, package.bundleId == summary.bundleId {
            StorePillButton(title: "Install", systemImage: "arrow.down.app") {
                install(package)
            }
        } else if model.acquiringLicence {
            StorePillProgress()
        } else if case .owned? = model.licenceState {
            CloudDownloadButton { Task { await model.downloadLatest() } }
        } else if summary.isFreeApp {
            StorePillButton(title: "Get") {
                Task { await model.getLicence() }
            }
        } else {
            // Paid apps are never bought; the price button explains why. The
            // price wears the same capsule as the store's price buttons.
            let price = model.productInfo?.price ?? summary.price
            StorePillButton(title: price.isEmpty ? "Paid" : price) {
                model.licenceError = paidMessage
            }
        }
    }

    // The store's info strip: RATINGS | AGE RATING | CHART | DEVELOPER.
    private var stripEntries: [ProductInfoEntry] {
        if let info = model.productInfo {
            var entries: [ProductInfoEntry] = []
            if let rating = info.rating {
                let label = info.ratingCount.map { "\(shortCount($0)) RATINGS" } ?? "RATINGS"
                entries.append(ProductInfoEntry(label: label, value: String(format: "%.1f", rating), showsStars: true))
            }
            entries.append(ProductInfoEntry(
                label: "AGE RATING",
                value: info.ageRating.isEmpty ? "4+" : info.ageRating))
            if let rank = chartRank, !rank.category.isEmpty {
                entries.append(ProductInfoEntry(label: "CHART", value: "No.\(rank.rank)", subvalue: rank.category))
            }
            if !info.developer.isEmpty {
                entries.append(ProductInfoEntry(
                    label: "DEVELOPER", value: "",
                    subvalue: info.developer, symbol: "person.crop.circle.fill",
                    action: { Task { await model.openDeveloper(name: info.developer) } }))
            }
            if entries.isEmpty {
                entries.append(ProductInfoEntry(label: "AGE RATING", value: info.ageRating.isEmpty ? "4+" : info.ageRating))
            }
            return entries
        }
        return [
            ProductInfoEntry(label: "RATINGS", value: "-"),
            ProductInfoEntry(label: "AGE RATING", value: "-"),
            ProductInfoEntry(label: "CHART", value: "-"),
            ProductInfoEntry(label: "DEVELOPER", value: "-", symbol: "person.crop.circle.fill"),
        ]
    }

    // The app's chart position among the charts loaded this session.
    private var chartRank: (rank: Int, category: String)? {
        guard let summary = model.selected else { return nil }
        for (_, apps) in feeds.charts {
            if let index = apps.firstIndex(where: { $0.id == summary.id }) {
                return (index + 1, apps[index].category)
            }
        }
        return nil
    }

    private func shortCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000
            return millions >= 10 ? "\(Int(millions))M" : String(format: "%.1fM", millions)
        }
        if count >= 1_000 {
            let thousands = Double(count) / 1_000
            return thousands >= 10 ? "\(Int(thousands))K" : String(format: "%.1fK", thousands)
        }
        return String(count)
    }

    // The store's Preview section: big rounded screenshots that open the
    // full-screen viewer.
    private func screenshotSection(_ info: AppDetails) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preview")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)
            ScreenshotCarousel(screenshots: info.screenshots, compact: UIDevice.current.userInterfaceIdiom == .pad) { index in
                screenshotIndex = index
            }
        }
        .padding(.vertical, 10)
    }

    // What's New, followed by the App Store-style link into the full version
    // history, where every release gets its own download button.
    @ViewBuilder
    private func whatsNewSection(_ summary: AppSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.app != nil {
                NavigationLink {
                    VersionHistoryView()
                } label: {
                    HStack(spacing: 4) {
                        Text("What's New")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            } else {
                StoreSectionTitle(title: "What's New")
            }

            if let info = model.productInfo, !info.whatsNew.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("Version")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(info.currentVersion)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    if let date = info.currentVersionDate {
                        Text(relativeDate(date))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(info.whatsNew)
                    .font(.subheadline)
                    .lineLimit(whatsNewExpanded ? nil : 4)
                if info.whatsNew.count > 220 {
                    Button(whatsNewExpanded ? "less" : "more") {
                        withAnimation { whatsNewExpanded.toggle() }
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.blue)
                    .buttonStyle(.plain)
                }
            } else if !model.loadingProductInfo {
                Text("Apple hasn't published release notes for the current version.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            versionHistoryLink(summary)
        }
    }

    // The store writes "3d ago"; RelativeDateTimeFormatter can't, so the
    // relative age is built by hand.
    private func relativeDate(_ date: Date) -> String {
        let days = max(0, Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0)
        if days == 0 { return "Today" }
        if days < 7 { return "\(days)d ago" }
        if days < 31 { return "\(days / 7)w ago" }
        if days < 365 { return "\(days / 30)mo ago" }
        return "\(days / 365)y ago"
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
                 ? "Older versions appear here after you tap Get."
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
            if info.description.count > 320 {
                Button(descriptionExpanded ? "less" : "more") {
                    withAnimation { descriptionExpanded.toggle() }
                }
                .font(.subheadline)
                .foregroundStyle(Color.blue)
                .buttonStyle(.plain)
            }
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
                    StarsRow(rating: rating)
                    if let count = info.ratingCount {
                        Text("\(shortCount(count)) Ratings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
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
                    Text(isInstalledNow(package.bundleId)
                        ? "Installed — tap Open, or install again to replace it"
                        : "Downloaded, licence written in")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                StorePillButton(title: "Install", systemImage: "arrow.down.app") {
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

                if model.app != nil, !model.versionIDs.isEmpty {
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

// The developer page the product page's DEVELOPER cell opens, laid out like
// the store's artist page: a large title with the developer's name and the
// list of their apps, each row tappable into its product page with the same
// action pills the rest of the store uses.
@MainActor
struct DeveloperPageView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if let page = model.developer {
                content(page)
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func content(_ page: DeveloperPage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(page.name)
                    .font(.title2.weight(.bold))
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                if model.loadingDeveloper && page.apps.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading \(page.name)'s apps…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 28)
                } else if page.apps.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("No apps found for this developer in the \(StoreRegion.name(for: model.region)) store")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(page.apps.enumerated()), id: \.element.id) { index, app in
                            developerRow(app)
                            if index < page.apps.count - 1 {
                                AppStoreDivider(inset: 16 + 52 + 12)
                            }
                        }
                    }
                    .padding(.top, 10)
                }

                MadeByFooter()
                    .padding(.vertical, 18)
            }
        }
        .background(Color(.systemBackground))
        .readableWidth(background: Color(.systemBackground))
        .navigationTitle(page.name)
    }

    private func developerRow(_ app: AppSummary) -> some View {
        HStack(spacing: 12) {
            AppIcon(url: app.artworkURL, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let category = app.category, !category.isEmpty {
                    Text(category)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            StoreActionPill(app: app)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { Haptics.light(); model.choose(app) }
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
    }
}
