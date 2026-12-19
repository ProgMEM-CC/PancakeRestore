import SwiftUI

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
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        StoreTrailingItems()
                    }
                }
                .navigationDestination(isPresented: Binding(
                    get: { model.selected != nil },
                    set: { if !$0 { model.closeApp() } }
                )) {
                    AppDetailView()
                }
        }
    }
}

// MARK: - Today

// The Today page: big cards for a few apps worth looking at, a horizontal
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
        VStack(alignment: .leading, spacing: 20) {
            Text(Self.todayEyebrow)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(apps.prefix(3)) { app in
                StoreCard(app: app.summary)
                StoreCardFooter(app: app.summary)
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

// A Today-style card: the app's artwork fills the card behind a gradient,
// with the eyebrow and the app's name on top, exactly like the App Store's
// featured cards. Passing no app shows a redacted placeholder while the
// charts load.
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
        if let url = app?.artworkURL {
            AsyncImage(url: url) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 1.5, opaque: true)
            } placeholder: {
                Color(.systemGray4)
            }
        } else {
            Color(.systemGray4)
        }
    }
}

// The row under a Today card: small icon, name, developer and the action
// pill, mirroring how the App Store places GET under its cards.
@MainActor
struct StoreCardFooter: View {
    var app: AppSummary
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.choose(app)
            } label: {
                HStack(spacing: 10) {
                    AppIcon(url: app.artworkURL, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(app.developer.isEmpty ? "App Store" : app.developer)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 8)
            StoreActionPill(app: app)
        }
        .storeContextMenu(app, isFavourite: model.isFavourite(app)) {
            model.toggleFavourite(app)
        }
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

// The Games and Apps pages are the same layout over different charts: a
// featured card, then numbered top-free and top-paid lists with the App
// Store's rank numbers.
@MainActor
struct ChartListView: View {
    var title: String
    var kinds: (ChartKind, ChartKind)

    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared

    var body: some View {
        StorefrontShell {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if let free = feeds.charts[kinds.0], !free.isEmpty {
                        if let first = free.first {
                            StoreCard(app: first.summary)
                            StoreCardFooter(app: first.summary)
                        }
                        chartCard(kinds.0, apps: free.dropFirst(3).prefix(20).enumerated().map { ($0.offset + 1, $0.element) })
                        if let paid = feeds.charts[kinds.1], !paid.isEmpty {
                            chartCard(kinds.1, apps: paid.prefix(15).enumerated().map { ($0.offset + 1, $0.element) })
                        }
                    } else if feeds.failed.contains(kinds.0) {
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
            .task(id: model.region) {
                await feeds.load(kinds.0, region: model.region)
                await feeds.load(kinds.1, region: model.region)
            }
            .refreshable {
                await feeds.load(kinds.0, region: model.region, force: true)
                await feeds.load(kinds.1, region: model.region, force: true)
            }
        }
    }

    private func chartCard(_ kind: ChartKind, apps: [(rank: Int, app: ChartApp)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(kind.eyebrow)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
                .padding(.horizontal, 4)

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
                    await feeds.load(kinds.0, region: model.region, force: true)
                    await feeds.load(kinds.1, region: model.region, force: true)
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

// MARK: - Arcade

// The Arcade page keeps the App Store's third tab alive: a bold hero banner
// and a grid of games whose every version can be brought back.
@MainActor
struct ArcadeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var feeds = StoreFeedStore.shared

    var body: some View {
        StorefrontShell {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    hero

                    if let games = feeds.charts[.topFreeGames], !games.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("ARCADE CLASSICS, FREE")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 14)], spacing: 16) {
                                ForEach(games.prefix(18)) { game in
                                    MiniAppCard(app: game.summary)
                                }
                            }
                        }
                    } else if feeds.failed.contains(.topFreeGames) {
                        VStack(spacing: 10) {
                            Text("Games couldn't load")
                                .font(.subheadline.weight(.semibold))
                            Button("Try Again") {
                                Task { await feeds.load(.topFreeGames, region: model.region, force: true) }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.blue)
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                    }

                    Text("PancakeRestore edition — not Apple Arcade. Every game here can be opened, downgraded and installed again, version by version.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 20)

                    MadeByFooter()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .readableWidth(background: Color(.systemGroupedBackground))
            .navigationTitle("Arcade")
            .navigationBarTitleDisplayMode(.large)
            .task(id: model.region) {
                await feeds.load(.topFreeGames, region: model.region)
            }
            .refreshable {
                await feeds.load(.topFreeGames, region: model.region, force: true)
            }
        }
    }

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [Color(red: 0.98, green: 0.29, blue: 0.35), Color(red: 0.87, green: 0.15, blue: 0.31), Color(red: 0.55, green: 0.08, blue: 0.45)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 6) {
                Text("PLAY IT AGAIN")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("Games worth a second run")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                Text("Popular games from the charts, ready to restore — even versions the store stopped listing.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.leading)
            }
            .padding(18)
        }
        .frame(height: 210)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
