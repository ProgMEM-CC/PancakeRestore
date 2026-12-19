import Foundation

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

// Which chart to show. The slugs are the feed names on itunes.apple.com;
// games use the Games genre (6014) of the same all-apps feeds.
enum ChartKind: String, CaseIterable, Identifiable, Hashable {
    case topFreeApps = "topfreeapplications"
    case topPaidApps = "toppaidapplications"
    case topFreeGames = "topfreegames"
    case topPaidGames = "toppaidgames"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topFreeApps: "Top Free Apps"
        case .topPaidApps: "Top Paid Apps"
        case .topFreeGames: "Top Free Games"
        case .topPaidGames: "Top Paid Games"
        }
    }

    var eyebrow: String {
        switch self {
        case .topFreeApps: "TOP FREE APPS"
        case .topPaidApps: "TOP PAID APPS"
        case .topFreeGames: "TOP FREE GAMES"
        case .topPaidGames: "TOP PAID GAMES"
        }
    }

    var isGames: Bool {
        self == .topFreeGames || self == .topPaidGames
    }

    var isPaid: Bool {
        self == .topPaidApps || self == .topPaidGames
    }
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
    // decoder tries both shapes.
    static func fetch(_ kind: ChartKind, region: String) async throws -> [ChartApp] {
        guard let components = URLComponents(string: "https://itunes.apple.com/\(region.lowercased())/rss/\(kind.rawValue)/limit=30/json") else {
            throw CoreError(kind: "charts", message: "The chart feed address is broken.")
        }
        guard let url = components.url else {
            throw CoreError(kind: "charts", message: "The chart feed address is broken.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError(kind: "charts", message: "The chart feed answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return parse(data)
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
