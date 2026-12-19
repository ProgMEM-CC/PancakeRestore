import Foundation
import SwiftUI

// One app in a Top Charts list, parsed from Apple's public iTunes RSS feeds
// (the same source the App Store charts are built from). Feeds carry the
// bundle ID, so the GET pill can check whether the app is installed, and the
// price string, so paid apps show their price exactly like the store does.
struct ChartApp: Identifiable, Hashable, Codable {
    var id: Int64
    var bundleId: String
    var name: String
    var developer: String
    var artworkURL: URL?
    var price: String
    var category: String

    var summary: AppSummary {
        AppSummary(
            id: id,
            bundleId: bundleId,
            name: name,
            developer: developer,
            artworkURL: artworkURL,
            price: price
        )
    }
}

// Which chart to show. A chart is a feed (top free / top paid) plus an
// optional genre filter — the Games charts use the Games genre (6014) and the
// category pages use their own genre, so every Browse card and genre chip is
// just another chart over the same two feeds.
struct ChartKind: Hashable, Codable, Identifiable {
    var feed: String
    var genre: Int?
    var title: String
    var eyebrow: String
    var isGames: Bool
    var isPaid: Bool

    var id: String { "\(feed)-\(genre.map(String.init) ?? "all")" }

    // Kept as the name the on-disk chart cache files use.
    var rawValue: String { id }
}

extension ChartKind {
    static let topFreeApps = ChartKind(
        feed: "topfreeapplications", genre: nil, title: "Top Free Apps",
        eyebrow: "TOP FREE APPS", isGames: false, isPaid: false)
    static let topPaidApps = ChartKind(
        feed: "toppaidapplications", genre: nil, title: "Top Paid Apps",
        eyebrow: "TOP PAID APPS", isGames: false, isPaid: true)
    static let topFreeGames = ChartKind(
        feed: "topfreeapplications", genre: 6014, title: "Top Free Games",
        eyebrow: "TOP FREE GAMES", isGames: true, isPaid: false)
    static let topPaidGames = ChartKind(
        feed: "toppaidapplications", genre: 6014, title: "Top Paid Games",
        eyebrow: "TOP PAID GAMES", isGames: true, isPaid: true)

    // The paid chart of the same feed and genre, for category pages that show
    // a free list first and a paid list under it.
    var paidCounterpart: ChartKind {
        ChartKind(
            feed: "toppaidapplications", genre: genre,
            title: isGames ? "Top Paid Games" : "Top Paid Apps",
            eyebrow: isGames ? "TOP PAID GAMES" : "TOP PAID APPS",
            isGames: isGames, isPaid: true)
    }
}

// A genre chip on the Games and Apps pages. Each chip opens the free and paid
// charts of its genre.
struct GenreChip: Identifiable, Hashable {
    var title: String
    var symbol: String
    var genre: Int
    var isGames: Bool

    var id: String { "\(genre)-\(isGames)" }
}

extension GenreChip {
    static let games: [GenreChip] = [
        GenreChip(title: "Action", symbol: "flame.fill", genre: 7001, isGames: true),
        GenreChip(title: "Racing", symbol: "car.fill", genre: 7013, isGames: true),
        GenreChip(title: "Strategy", symbol: "shield.fill", genre: 7017, isGames: true),
        GenreChip(title: "Puzzle", symbol: "puzzlepiece.fill", genre: 7012, isGames: true),
        GenreChip(title: "Casual", symbol: "dice.fill", genre: 7003, isGames: true),
        GenreChip(title: "Simulation", symbol: "gearshape.2.fill", genre: 7015, isGames: true),
        GenreChip(title: "Card", symbol: "suit.club.fill", genre: 7005, isGames: true),
        GenreChip(title: "Adventure", symbol: "map.fill", genre: 7002, isGames: true),
        GenreChip(title: "Role Playing", symbol: "wand.and.stars.fill", genre: 7014, isGames: true),
    ]

    static let apps: [GenreChip] = [
        GenreChip(title: "Productivity", symbol: "paperplane.fill", genre: 6007, isGames: false),
        GenreChip(title: "Photo & Video", symbol: "camera.fill", genre: 6009, isGames: false),
        GenreChip(title: "Utilities", symbol: "wrench.and.screwdriver.fill", genre: 6002, isGames: false),
        GenreChip(title: "Social Networking", symbol: "person.2.fill", genre: 6005, isGames: false),
        GenreChip(title: "Music", symbol: "music.note.list", genre: 6008, isGames: false),
        GenreChip(title: "Education", symbol: "graduationcap.fill", genre: 6017, isGames: false),
        GenreChip(title: "Business", symbol: "briefcase.fill", genre: 6000, isGames: false),
        GenreChip(title: "Lifestyle", symbol: "leaf.fill", genre: 6012, isGames: false),
    ]

    var freeChart: ChartKind {
        ChartKind(
            feed: "topfreeapplications", genre: genre, title: title,
            eyebrow: title.uppercased(), isGames: isGames, isPaid: false)
    }

    var paidChart: ChartKind { freeChart.paidCounterpart }
}

// One gradient card in the Search page's Browse grid, like the store's
// category cards. Most cards open a category chart; the first four open the
// overall charts.
struct BrowseCard: Identifiable, Hashable {
    var title: String
    var symbol: String
    var colorTop: Color
    var colorBottom: Color
    var free: ChartKind
    var paid: ChartKind?

    var id: String { title }
}

extension BrowseCard {
    static let all: [BrowseCard] = [
        BrowseCard(title: "Top Downloaded Apps", symbol: "square.stack.3d.up.fill",
                   colorTop: Color(red: 0.36, green: 0.62, blue: 0.95), colorBottom: Color(red: 0.22, green: 0.45, blue: 0.85),
                   free: .topFreeApps, paid: .topPaidApps),
        BrowseCard(title: "Top Downloaded Games", symbol: "gamecontroller.fill",
                   colorTop: Color(red: 0.96, green: 0.62, blue: 0.30), colorBottom: Color(red: 0.88, green: 0.45, blue: 0.16),
                   free: .topFreeGames, paid: .topPaidGames),
        BrowseCard(title: "Top-Selling Apps", symbol: "cart.fill",
                   colorTop: Color(red: 0.42, green: 0.78, blue: 0.44), colorBottom: Color(red: 0.25, green: 0.62, blue: 0.33),
                   free: .topPaidApps, paid: nil),
        BrowseCard(title: "Top-Selling Games", symbol: "gamecontroller.fill",
                   colorTop: Color(red: 0.62, green: 0.48, blue: 0.94), colorBottom: Color(red: 0.45, green: 0.32, blue: 0.82),
                   free: .topPaidGames, paid: nil),
        BrowseCard(title: "Productivity", symbol: "paperplane.fill",
                   colorTop: Color(red: 0.55, green: 0.72, blue: 0.95), colorBottom: Color(red: 0.35, green: 0.55, blue: 0.90),
                   free: GenreChip(title: "Productivity", symbol: "paperplane.fill", genre: 6007, isGames: false).freeChart,
                   paid: GenreChip(title: "Productivity", symbol: "paperplane.fill", genre: 6007, isGames: false).paidChart),
        BrowseCard(title: "Photo & Video", symbol: "camera.fill",
                   colorTop: Color(red: 0.98, green: 0.80, blue: 0.36), colorBottom: Color(red: 0.92, green: 0.64, blue: 0.20),
                   free: GenreChip(title: "Photo & Video", symbol: "camera.fill", genre: 6009, isGames: false).freeChart,
                   paid: GenreChip(title: "Photo & Video", symbol: "camera.fill", genre: 6009, isGames: false).paidChart),
        BrowseCard(title: "Utilities", symbol: "wrench.and.screwdriver.fill",
                   colorTop: Color(red: 0.97, green: 0.66, blue: 0.32), colorBottom: Color(red: 0.88, green: 0.48, blue: 0.18),
                   free: GenreChip(title: "Utilities", symbol: "wrench.and.screwdriver.fill", genre: 6002, isGames: false).freeChart,
                   paid: GenreChip(title: "Utilities", symbol: "wrench.and.screwdriver.fill", genre: 6002, isGames: false).paidChart),
        BrowseCard(title: "Social Networking", symbol: "person.2.fill",
                   colorTop: Color(red: 0.66, green: 0.52, blue: 0.95), colorBottom: Color(red: 0.50, green: 0.36, blue: 0.86),
                   free: GenreChip(title: "Social Networking", symbol: "person.2.fill", genre: 6005, isGames: false).freeChart,
                   paid: GenreChip(title: "Social Networking", symbol: "person.2.fill", genre: 6005, isGames: false).paidChart),
        BrowseCard(title: "Puzzle Games", symbol: "puzzlepiece.fill",
                   colorTop: Color(red: 0.42, green: 0.66, blue: 0.93), colorBottom: Color(red: 0.28, green: 0.50, blue: 0.84),
                   free: GenreChip.games[3].freeChart, paid: GenreChip.games[3].paidChart),
        BrowseCard(title: "Lifestyle", symbol: "leaf.fill",
                   colorTop: Color(red: 0.55, green: 0.80, blue: 0.55), colorBottom: Color(red: 0.36, green: 0.66, blue: 0.40),
                   free: GenreChip(title: "Lifestyle", symbol: "leaf.fill", genre: 6012, isGames: false).freeChart,
                   paid: GenreChip(title: "Lifestyle", symbol: "leaf.fill", genre: 6012, isGames: false).paidChart),
        BrowseCard(title: "Strategy Games", symbol: "shield.fill",
                   colorTop: Color(red: 0.60, green: 0.55, blue: 0.95), colorBottom: Color(red: 0.44, green: 0.38, blue: 0.84),
                   free: GenreChip.games[2].freeChart, paid: GenreChip.games[2].paidChart),
        BrowseCard(title: "Casual Games", symbol: "dice.fill",
                   colorTop: Color(red: 0.42, green: 0.78, blue: 0.80), colorBottom: Color(red: 0.24, green: 0.62, blue: 0.68),
                   free: GenreChip.games[4].freeChart, paid: GenreChip.games[4].paidChart),
        BrowseCard(title: "Business", symbol: "briefcase.fill",
                   colorTop: Color(red: 0.72, green: 0.62, blue: 0.52), colorBottom: Color(red: 0.55, green: 0.45, blue: 0.36),
                   free: GenreChip(title: "Business", symbol: "briefcase.fill", genre: 6000, isGames: false).freeChart,
                   paid: GenreChip(title: "Business", symbol: "briefcase.fill", genre: 6000, isGames: false).paidChart),
        BrowseCard(title: "Action Games", symbol: "flame.fill",
                   colorTop: Color(red: 0.95, green: 0.52, blue: 0.36), colorBottom: Color(red: 0.86, green: 0.34, blue: 0.22),
                   free: GenreChip.games[0].freeChart, paid: GenreChip.games[0].paidChart),
        BrowseCard(title: "Card Games", symbol: "suit.club.fill",
                   colorTop: Color(red: 0.94, green: 0.55, blue: 0.72), colorBottom: Color(red: 0.85, green: 0.38, blue: 0.58),
                   free: GenreChip.games[6].freeChart, paid: GenreChip.games[6].paidChart),
        BrowseCard(title: "Simulation Games", symbol: "gearshape.2.fill",
                   colorTop: Color(red: 0.45, green: 0.72, blue: 0.92), colorBottom: Color(red: 0.28, green: 0.55, blue: 0.82),
                   free: GenreChip.games[5].freeChart, paid: GenreChip.games[5].paidChart),
        BrowseCard(title: "Role Playing Games", symbol: "wand.and.stars.fill",
                   colorTop: Color(red: 0.68, green: 0.50, blue: 0.94), colorBottom: Color(red: 0.52, green: 0.34, blue: 0.82),
                   free: GenreChip.games[8].freeChart, paid: GenreChip.games[8].paidChart),
        BrowseCard(title: "Music", symbol: "music.note.list",
                   colorTop: Color(red: 0.95, green: 0.48, blue: 0.62), colorBottom: Color(red: 0.88, green: 0.30, blue: 0.46),
                   free: GenreChip(title: "Music", symbol: "music.note.list", genre: 6008, isGames: false).freeChart,
                   paid: GenreChip(title: "Music", symbol: "music.note.list", genre: 6008, isGames: false).paidChart),
        BrowseCard(title: "Education", symbol: "graduationcap.fill",
                   colorTop: Color(red: 0.42, green: 0.76, blue: 0.74), colorBottom: Color(red: 0.26, green: 0.60, blue: 0.62),
                   free: GenreChip(title: "Education", symbol: "graduationcap.fill", genre: 6017, isGames: false).freeChart,
                   paid: GenreChip(title: "Education", symbol: "graduationcap.fill", genre: 6017, isGames: false).paidChart),
        BrowseCard(title: "Adventure Games", symbol: "map.fill",
                   colorTop: Color(red: 0.82, green: 0.64, blue: 0.44), colorBottom: Color(red: 0.66, green: 0.48, blue: 0.30),
                   free: GenreChip.games[7].freeChart, paid: GenreChip.games[7].paidChart),
    ]
}

// Loads and caches the charts. The feeds answer fast, but they are still
// network calls, so results are cached in memory per session and on disk for
// six hours; opening a tab shows the cache at once and refreshes quietly.
@MainActor
final class StoreFeedStore: ObservableObject {
    static let shared = StoreFeedStore()

    @Published private(set) var charts: [ChartKind: [ChartApp]] = [:]
    @Published private(set) var loading: Set<ChartKind> = []
    @Published private(set) var failed: Set<ChartKind> = []

    private var loadedRegion = ""
    private let cacheTTL: TimeInterval = 6 * 60 * 60

    func load(_ kind: ChartKind, region: String, force: Bool = false) async {
        if !force, region == loadedRegion, let cached = charts[kind], !cached.isEmpty { return }
        if loading.contains(kind) { return }

        if !force, let cached = Self.diskCache(kind, region: region, ttl: cacheTTL) {
            charts[kind] = cached
            failed.remove(kind)
            loadedRegion = region
        }

        loading.insert(kind)
        defer { loading.remove(kind) }
        do {
            let apps = try await Self.fetch(kind, region: region)
            charts[kind] = apps
            failed.remove(kind)
            loadedRegion = region
            Self.writeDiskCache(apps, kind: kind, region: region)
        } catch {
            if (charts[kind] ?? []).isEmpty {
                if let cached = Self.diskCache(kind, region: region, ttl: .infinity) {
                    charts[kind] = cached
                    failed.remove(kind)
                } else {
                    failed.insert(kind)
                }
            }
        }
    }

    // Fetches one chart. The legacy RSS endpoint answers with feed.entry;
    // when a feed holds a single app the JSON arrives as one object, so the
    // decoder tries both shapes. Apple retired some of these feeds (the
    // games ones answer HTTP 400 in every region), so a failure falls back
    // to the genre-filtered all-apps feed and then to Apple's marketing RSS.
    static func fetch(_ kind: ChartKind, region: String) async throws -> [ChartApp] {
        var apps = (try? await fetchRSS(kind.feed, region: region, limit: 30, genre: kind.genre)) ?? []
        if apps.isEmpty {
            ConsoleLog.shared.add(.warn, "The \(kind.title) chart came back empty in \(region); trying the wider feed instead")
            apps = (try? await fetchRSS(kind.feed, region: region, limit: 200, genre: kind.genre)) ?? []
        }
        if apps.isEmpty, kind.genre == nil {
            ConsoleLog.shared.add(.warn, "The \(kind.title) chart feeds are unavailable in \(region); trying Apple's marketing feed instead")
            apps = (try? await fetchMarketing(kind, region: region, limit: 30)) ?? []
        }
        if apps.isEmpty {
            throw CoreError(kind: "charts", message: "The \(kind.title) chart isn't available in this store right now.")
        }
        return apps
    }

    private static func fetchRSS(_ feed: String, region: String, limit: Int, genre: Int?) async throws -> [ChartApp] {
        var path = "\(region.lowercased())/rss/\(feed)/limit=\(limit)/json"
        if let genre {
            // The genre filter goes after the limit in the feed address.
            path = "\(region.lowercased())/rss/\(feed)/limit=\(limit)/genre=\(genre)/json"
        }
        guard let components = URLComponents(string: "https://itunes.apple.com/\(path)") else {
            throw CoreError(kind: "charts", message: "The chart feed address is broken.")
        }
        guard let url = components.url else {
            throw CoreError(kind: "charts", message: "The chart feed address is broken.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError(kind: "charts", message: "The chart feed answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return parse(data)
    }

    // Apple's marketing RSS (rss.applemarketingtools.com) still works in every
    // region, but only lists apps: it is the last-resort source for the two
    // app charts. It has no bundle ID, so installed detection does its best
    // with the app ID alone.
    private static func fetchMarketing(_ kind: ChartKind, region: String, limit: Int) async throws -> [ChartApp] {
        let chart = kind.isPaid ? "top-paid" : "top-free"
        guard let url = URL(string: "https://rss.applemarketingtools.com/api/v2/\(region.lowercased())/apps/\(chart)/\(limit)/apps.json") else {
            throw CoreError(kind: "charts", message: "The chart feed address is broken.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError(kind: "charts", message: "The chart feed answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        struct Envelope: Decodable {
            var feed: Feed
        }
        struct Feed: Decodable {
            var results: [Item]
        }
        struct Item: Decodable {
            var id: Int64
            var name: String
            var artistName: String?
            var artworkUrl100: String?
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        return envelope.feed.results.compactMap { item in
            let artwork = (item.artworkUrl100 ?? "").replacingOccurrences(of: "100x100bb", with: "512x512bb")
            return ChartApp(
                id: item.id,
                bundleId: "",
                name: item.name,
                developer: item.artistName ?? "",
                artworkURL: URL(string: artwork),
                price: kind.isPaid ? "" : "Get",
                category: ""
            )
        }
    }

    private static func parse(_ data: Data) -> [ChartApp] {
        struct Envelope: Decodable {
            var feed: Feed
        }
        struct Feed: Decodable {
            var entry: [Entry]?
            var oneEntry: Entry?

            enum CodingKeys: String, CodingKey {
                case entry
                case oneEntry = "Entry"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                entry = try? container.decode([Entry].self, forKey: .entry)
                oneEntry = try? container.decode(Entry.self, forKey: .oneEntry)
            }

            var items: [Entry] { entry ?? (oneEntry.map { [$0] } ?? []) }
        }
        struct Entry: Decodable {
            var id: IdBlock
            var name: LabelBlock
            var artist: LabelBlock
            var images: [LabelBlock]
            var price: LabelBlock?
            var category: CategoryBlock?

            enum CodingKeys: String, CodingKey {
                case id, name, artist, price, category
                case images = "im:image"
                case nameField = "im:name"
                case artistField = "im:artist"
                case priceField = "im:price"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decode(IdBlock.self, forKey: .id)
                name = try container.decode(LabelBlock.self, forKey: .nameField)
                artist = try container.decode(LabelBlock.self, forKey: .artistField)
                images = (try? container.decode([LabelBlock].self, forKey: .images)) ?? []
                price = try? container.decode(LabelBlock.self, forKey: .priceField)
                category = try? container.decode(CategoryBlock.self, forKey: .category)
            }
        }
        struct IdBlock: Decodable {
            var attributes: IdAttributes?
        }
        struct IdAttributes: Decodable {
            var appID: String
            var bundleID: String

            enum CodingKeys: String, CodingKey {
                case appID = "im:id"
                case bundleID = "im:bundleId"
            }
        }
        struct LabelBlock: Decodable {
            var label: String
        }
        struct CategoryBlock: Decodable {
            var attributes: CategoryAttributes?
        }
        struct CategoryAttributes: Decodable {
            var label: String
        }

        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return [] }
        return envelope.feed.items.compactMap { entry in
            guard let rawID = entry.id.attributes?.appID, let id = Int64(rawID) else { return nil }
            let image = entry.images.last?.label ?? ""
            let artwork = URL(string: upgradedArtworkURL(image))
            return ChartApp(
                id: id,
                bundleId: entry.id.attributes?.bundleID ?? "",
                name: entry.name.label,
                developer: entry.artist.label,
                artworkURL: artwork,
                price: entry.price?.label ?? "",
                category: entry.category?.attributes?.label ?? ""
            )
        }
    }

    // The feed serves icons at 100x100; Apple's image servers honour larger
    // sizes on the same path, so the request is rewritten for a crisp icon.
    private static func upgradedArtworkURL(_ raw: String) -> String {
        guard raw.contains("100x100bb") else { return raw }
        return raw.replacingOccurrences(of: "100x100bb", with: "512x512bb")
    }

    // Disk cache: one JSON file per chart in Caches, holding the region,
    // the time it was written and the apps.
    private static func cacheURL(_ kind: ChartKind) -> URL {
        URL.cachesDirectory.appending(path: "chart-\(kind.rawValue).json")
    }

    private struct DiskCache: Codable {
        var region: String
        var written: Date
        var apps: [ChartApp]
    }

    private static func writeDiskCache(_ apps: [ChartApp], kind: ChartKind, region: String) {
        let payload = DiskCache(region: region, written: Date(), apps: apps)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: cacheURL(kind), options: .atomic)
    }

    private static func diskCache(_ kind: ChartKind, region: String, ttl: TimeInterval) -> [ChartApp]? {
        guard let data = try? Data(contentsOf: cacheURL(kind)),
              let payload = try? JSONDecoder().decode(DiskCache.self, from: data),
              payload.region == region,
              !payload.apps.isEmpty else { return nil }
        if ttl.isFinite, Date().timeIntervalSince(payload.written) > ttl { return nil }
        return payload.apps
    }
}
