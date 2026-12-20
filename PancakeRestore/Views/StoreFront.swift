import SwiftUI

// The toolbar items and product-page destination every page of the store
// shares. Pages that are pushed inside a tab's stack (genre charts, Browse
// categories) use this directly; the tab roots wrap it in StorefrontShell.
extension View {
    func storeChrome() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                StoreTrailingItems()
            }
        }
    }
}

// Every page of the store front shares the same shell: a white page under a
// large title, the profile button and download activity in the top corner,
// and the product page pushed in place when an app is tapped.
@MainActor
private struct StorefrontShell<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        NavigationStack {
            content()
                .storeChrome()
                .navigationDestination(isPresented: Binding(
                    get: { model.selected != nil },
                    set: { if !$0 { model.closeApp() } }
                )) {
                    AppDetailView()
                }
        }
    }
}

// MARK: - Story cards

// The store's featured card: a blue eyebrow, the app's name as the headline,
// the developer as the subhead, and the artwork card below with the app row
// (icon, name and the Get pill) laid over its bottom edge. This is the shape
// of the Games page's PRE-ORDER card and the Today page's story cards.
@MainActor
struct StoryCard: View {
    var app: AppSummary
    var eyebrow: String
    var subhead: String?
    @EnvironmentObject private var model: AppModel

    var body: some View {
        // The whole card opens the product page, like tapping a Today story
        // in the store. The Get/Open pill inside stays its own button, so
        // tapping it acts without navigating.
        Button {
            model.choose(app)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(eyebrow)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(Color.blue)
                Text(app.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subhead ?? (app.developer.isEmpty ? "App Store" : app.developer))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                ZStack(alignment: .bottomLeading) {
                    artwork
                    LinearGradient(
                        colors: [Color.black.opacity(0.0), Color.black.opacity(0.55)],
                        startPoint: .center, endPoint: .bottom)
                    HStack(spacing: 10) {
                        AppIcon(url: app.artworkURL, size: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(captionLine)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        StoreActionPill(app: app)
                    }
                    .padding(14)
                }
                .frame(height: 300)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
    }

    private var captionLine: String {
        if let category = app.category, !category.isEmpty { return category }
        return app.developer.isEmpty ? "App Store" : app.developer
    }

    @ViewBuilder
    private var artwork: some View {
        // A clear base takes no intrinsic size, so the card keeps its fixed
        // height and the blurred artwork only fills it.
        Color.clear
            .overlay(
                AsyncImage(url: app.artworkURL) { image in
                    image
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 1.5, opaque: true)
                } placeholder: {
                    Color(.systemGray4)
                }
            )
            .clipped()
    }
}

// MARK: - Today

// The Today page: story cards for a few apps worth looking at, a horizontal
// strip of popular apps, the quick-downgrade story card, and recently viewed
// apps — laid out exactly like the App Store's Today tab.
@MainActor
struct TodayView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        StorefrontShell {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    updateCard

                    if let apps = feeds.charts[.topFreeApps], !apps.isEmpty {
                        featuredCards(apps)
                        popularStrip(apps)
                    } else if feeds.failed.contains(.topFreeApps) {
                        unavailableCard
                    } else {
                        placeholders
                    }

                    quickDowngradeCard

                    if !model.recents.isEmpty {
                        recentsStrip
                    }
                    MadeByFooter()
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .readableWidth(background: Color(.systemGroupedBackground))
            .navigationTitle("Today")
            .navigationBarTitleDisplayMode(.large)
            .task(id: model.region) {
                await feeds.load(.topFreeApps, region: model.region)
            }
            .refreshable {
                await feeds.load(.topFreeApps, region: model.region, force: true)
            }
        }
    }

    @ViewBuilder
    private var updateCard: some View {
        if updates.showBanner, let release = updates.available {
            Button {
                if let url = URL(string: "https://github.com/alishat0/PancakeRestore/releases/latest") {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PancakeRestore \(release.version)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("You have \(UpdateChecker.currentVersion). Update through AltStore, SideStore or the release page.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Button {
                        updates.dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LinearGradient(colors: [Color(red: 0.0, green: 0.48, blue: 1.0), Color(red: 0.0, green: 0.32, blue: 0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            }
            .buttonStyle(.plain)
        }
    }

    private func featuredCards(_ apps: [ChartApp]) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            Text(Self.todayEyebrow)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(apps.prefix(3)) { app in
                StoryCard(app: app.summary, eyebrow: "FEATURED")
            }
        }
    }

    private func popularStrip(_ apps: [ChartApp]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("POPULAR RIGHT NOW")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(apps.dropFirst(3).prefix(10)) { app in
                        MiniAppCard(app: app.summary)
                    }
                }
            }
        }
    }

    private var recentsStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RECENTLY VIEWED")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { model.clearRecents() }
                    .font(.footnote)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.blue)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(model.recents.prefix(10)) { app in
                        MiniAppCard(app: app)
                    }
                }
            }
        }
    }

    // The story card that hands off to search, styled like a Today card but
    // with the app's own gradient.
    private var quickDowngradeCard: some View {
        Button {
            model.tab = .downgrade
        } label: {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(
                    colors: [Color(red: 1.0, green: 0.58, blue: 0.0), Color(red: 0.92, green: 0.24, blue: 0.11)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 6) {
                    Text("HOW TO DOWNGRADE")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.9))
                    Text("Bring back any old version")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    Text("Search an app, open its page, then choose View More Versions to download any release Apple ever shipped.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.92))
                        .multilineTextAlignment(.leading)
                }
                .padding(16)
            }
            .frame(height: 190)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var unavailableCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("Today's picks couldn't load")
                .font(.subheadline.weight(.semibold))
            Button("Try Again") {
                Task { await feeds.load(.topFreeApps, region: model.region, force: true) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.blue)
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var placeholders: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<2, id: \.self) { _ in
                StoreCard(app: nil)
            }
        }
    }

    private static var todayEyebrow: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d"
        return formatter.string(from: Date()).uppercased()
    }
}

// A Today-style card kept for the redacted placeholders while charts load.
@MainActor
struct StoreCard: View {
    var app: AppSummary?

    var body: some View {
        ZStack(alignment: .topLeading) {
            artwork
            LinearGradient(
                colors: [Color.black.opacity(0.42), Color.black.opacity(0.12), Color.black.opacity(0.35)],
                startPoint: .top, endPoint: .bottom)
            if let app {
                VStack(alignment: .leading, spacing: 5) {
                    Text("FEATURED")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text(app.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(app.developer.isEmpty ? "App Store" : app.developer)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                }
                .padding(16)
            }
        }
        .frame(height: 300)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .redacted(reason: app == nil ? .placeholder : [])
    }

    @ViewBuilder
    private var artwork: some View {
        Color.clear
            .overlay(
                AsyncImage(url: app?.artworkURL) { image in
                    image
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 1.5, opaque: true)
                } placeholder: {
                    Color(.systemGray4)
                }
            )
            .clipped()
    }
}

// A small card for horizontal strips: icon on top, name, developer and the
// action pill below.
@MainActor
struct MiniAppCard: View {
    var app: AppSummary
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                model.choose(app)
            } label: {
                AppIcon(url: app.artworkURL, size: 100)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(app.developer.isEmpty ? "App Store" : app.developer)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            StoreActionPill(app: app)
        }
        .frame(width: 100)
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
    }
}

// MARK: - Chart pages (Games and Apps)

// The Games and Apps pages, built like the store's: a row of genre chips,
// a featured story card, a short "What We're Playing" list, then the numbered
// Top Free and Top Paid charts with the store's rank numbers.
@MainActor
struct ChartListView: View {
    var title: String
    var free: ChartKind
    var paid: ChartKind?
    var chips: [GenreChip]
    var embedded: Bool

    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared

    init(
        title: String,
        free: ChartKind,
        paid: ChartKind? = nil,
        chips: [GenreChip] = [],
        embedded: Bool = false
    ) {
        self.title = title
        self.free = free
        self.paid = paid
        self.chips = chips
        self.embedded = embedded
    }

    var body: some View {
        Group {
            if embedded {
                content
                    .storeChrome()
            } else {
                StorefrontShell {
                    content
                }
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !chips.isEmpty {
                    chipsRow
                }

                if let apps = feeds.charts[free], !apps.isEmpty {
                    if let first = apps.first {
                        StoryCard(
                            app: first.summary,
                            eyebrow: free.isGames ? "TOP FREE GAME" : "TOP FREE APP",
                            subhead: first.summary.category ?? first.developer)
                    }
                    if apps.count > 1 {
                        playingSection(apps)
                    }
                    let freeRows = chartRows(apps, startingAt: 5)
                    if !freeRows.isEmpty {
                        chartCard(free, apps: freeRows)
                    }
                    if let paid, let paidApps = feeds.charts[paid], !paidApps.isEmpty {
                        chartCard(paid, apps: paidApps.prefix(15).enumerated().map { ($0.offset + 1, $0.element) })
                    }
                } else if feeds.failed.contains(free) {
                    unavailableCard
                } else {
                    placeholders
                }

                MadeByFooter()
                    .padding(.bottom, 24)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .readableWidth(background: Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(for: GenreChip.self) { chip in
            ChartListView(
                title: chip.title, free: chip.freeChart, paid: chip.paidChart,
                chips: [], embedded: true)
        }
        .task(id: model.region) {
            await feeds.load(free, region: model.region)
            if let paid { await feeds.load(paid, region: model.region) }
        }
        .refreshable {
            await feeds.load(free, region: model.region, force: true)
            if let paid { await feeds.load(paid, region: model.region, force: true) }
        }
    }

    // The store's genre chips: grey capsules with a symbol, opening the
    // category's chart page.
    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(chips) { chip in
                    NavigationLink(value: chip) {
                        HStack(spacing: 6) {
                            Image(systemName: chip.symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(chip.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color(.systemGray5)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // "What We're Playing": the store shows a short list of rows with the
    // action pill under its featured card. Ranks stay continuous: the
    // featured card is rank 1, these rows are 2-4, the chart starts at 5.
    private func playingSection(_ apps: [ChartApp]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("What We're Playing")
                    .font(.title2.weight(.bold))
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 6)

            VStack(spacing: 0) {
                let rows = Array(apps.dropFirst(1).prefix(3).enumerated().map { (rank: $0.offset + 2, app: $0.element) })
                ForEach(rows, id: \.app.id) { item in
                    ChartRow(rank: item.rank, app: item.app)
                    if item.rank != rows.last?.rank {
                        AppStoreDivider(inset: 16 + 24 + 12)
                    }
                }
            }
        }
    }

    private func chartRows(_ apps: [ChartApp], startingAt rank: Int) -> [(rank: Int, app: ChartApp)] {
        Array(apps.dropFirst(rank - 1).prefix(20).enumerated().map { (offset, app) in
            (rank: rank + offset, app: app)
        })
    }

    private func chartCard(_ kind: ChartKind, apps: [(rank: Int, app: ChartApp)]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                Text("\(chartYear) \(kind.title) Chart")
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                ForEach(Array(apps), id: \.app.id) { item in
                    ChartRow(rank: item.rank, app: item.app)
                    if item.rank != apps.last?.rank {
                        AppStoreDivider(inset: 16 + 24 + 12)
                    }
                }
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.systemBackground)))
        }
    }

    private var chartYear: String {
        String(Calendar.current.component(.year, from: Date()))
    }

    private var unavailableCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("Charts aren't available in the \(StoreRegion.name(for: model.region)) store right now")
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
            Button("Try Again") {
                Task {
                    await feeds.load(free, region: model.region, force: true)
                    if let paid { await feeds.load(paid, region: model.region, force: true) }
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.blue)
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var placeholders: some View {
        VStack(spacing: 20) {
            StoreCard(app: nil)
            VStack(spacing: 14) {
                ForEach(0..<6, id: \.self) { _ in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(.systemGray4))
                            .frame(width: 18, height: 18)
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.systemGray4))
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 5) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(.systemGray4))
                                .frame(width: 150, height: 11)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(.systemGray4))
                                .frame(width: 90, height: 10)
                        }
                        Spacer()
                        Capsule()
                            .fill(Color(.systemGray4))
                            .frame(width: 64, height: 30)
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.systemBackground)))
            .redacted(reason: .placeholder)
        }
    }
}

// One numbered chart row, exactly like the App Store's Top Charts: the rank,
// the icon, name, developer and category, and the action pill on the right.
// Tapping the row opens the product page; the pill acts on its own.
@MainActor
struct ChartRow: View {
    var rank: Int
    var app: ChartApp
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button {
            model.choose(app.summary)
        } label: {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .trailing)
                AppIcon(url: app.artworkURL, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(app.developer.isEmpty ? "App Store" : app.developer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !app.category.isEmpty {
                        Text(app.category)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                StoreActionPill(app: app.summary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .storeContextMenu(app.summary, isFavourite: model.isFavourite(app.summary)) {
            model.toggleFavourite(app.summary)
        }
    }
}
