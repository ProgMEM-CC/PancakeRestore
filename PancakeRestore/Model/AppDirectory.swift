import Foundation

struct AppSummary: Codable, Hashable, Identifiable {
    var id: Int64
    var bundleId: String
    var name: String
    var developer: String
    var artworkURL: URL?
    var price: String
    // Extra product facts carried straight from Apple's search API, so the
    // store-style rows can show ratings, a category line and screenshots
    // without any extra requests. Optional everywhere: older saved
    // favourites and the chart feeds don't have them.
    var category: String?
    var rating: Double?
    var ratingCount: Int?
    var screenshots: [URL]?

    var title: String { name.isEmpty ? bundleId : name }

    init(
        id: Int64, bundleId: String, name: String, developer: String,
        artworkURL: URL?, price: String,
        category: String? = nil, rating: Double? = nil,
        ratingCount: Int? = nil, screenshots: [URL]? = nil
    ) {
        self.id = id
        self.bundleId = bundleId
        self.name = name
        self.developer = developer
        self.artworkURL = artworkURL
        self.price = price
        self.category = category
        self.rating = rating
        self.ratingCount = ratingCount
        self.screenshots = screenshots
    }

    // decodeIfPresent everywhere, so JSON saved by earlier versions of the
    // app (favourites and recents without the new fields) still loads.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int64.self, forKey: .id)
        bundleId = try container.decode(String.self, forKey: .bundleId)
        name = try container.decode(String.self, forKey: .name)
        developer = try container.decode(String.self, forKey: .developer)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        price = try container.decode(String.self, forKey: .price)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        rating = try container.decodeIfPresent(Double.self, forKey: .rating)
        ratingCount = try container.decodeIfPresent(Int.self, forKey: .ratingCount)
        screenshots = try container.decodeIfPresent([URL].self, forKey: .screenshots)
    }

    private enum CodingKeys: String, CodingKey {
        case id, bundleId, name, developer, artworkURL, price
        case category, rating, ratingCount, screenshots
    }

    // A compact ratings string like the store writes under its rows: "71k".
    var ratingCountText: String? {
        guard let ratingCount, ratingCount > 0 else { return nil }
        if ratingCount >= 1_000_000 {
            let millions = Double(ratingCount) / 1_000_000
            return millions >= 10 ? "\(Int(millions))M" : String(format: "%.1fM", millions)
        }
        if ratingCount >= 1_000 {
            let thousands = Double(ratingCount) / 1_000
            return thousands >= 10 ? "\(Int(thousands))K" : String(format: "%.1fK", thousands)
        }
        return String(ratingCount)
    }
}

extension AppSummary {
    // True when the store price string suggests a free app ("Get", "Free",
    // "$0", "0,00 €"). Unknown prices count as free: tapping GET explains
    // that paid apps are never bought, so nothing can go wrong.
    var isFreeApp: Bool {
        let text = price.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        let lowered = text.lowercased()
        if lowered == "get" || lowered == "free" { return true }
        let digits = text.filter { $0.isNumber }
        return digits.isEmpty || digits.allSatisfy { $0 == "0" }
    }
}

enum VersionSource {
    case server
    case apple
    case manual
}

struct StoreRegion: Identifiable, Hashable {
    var code: String
    var name: String

    var id: String { code }

    static let all: [StoreRegion] = Locale.Region.isoRegions
        .map(\.identifier)
        .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        .compactMap { code in
            guard let name = Locale.current.localizedString(forRegionCode: code) else { return nil }
            return StoreRegion(code: code.uppercased(), name: name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    static var deviceDefault: String {
        Locale.current.region?.identifier.uppercased() ?? "US"
    }

    static func name(for code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }
}

enum AppDirectory {
    private struct Response: Decodable {
        var results: [Item]
    }

    private struct Item: Decodable {
        var trackId: Int64
        var bundleId: String
        var trackName: String
        var artistName: String?
        var artworkUrl100: String?
        var formattedPrice: String?
        var primaryGenreName: String?
        var averageUserRating: Double?
        var userRatingCount: Int?
        var screenshotUrls: [String]?
    }

    static func search(_ term: String, region: String, platform: String) async throws -> [AppSummary] {
        try await fetch("search", [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: region.lowercased()),
            URLQueryItem(name: "entity", value: platform == "ipad" ? "iPadSoftware" : "software"),
            URLQueryItem(name: "limit", value: "30"),
        ])
    }

    static func lookup(appID: Int64, bundleID: String, region: String) async -> AppSummary? {
        var items = [URLQueryItem(name: "country", value: region.lowercased())]
        if appID != 0 {
            items.append(URLQueryItem(name: "id", value: String(appID)))
        } else {
            items.append(URLQueryItem(name: "bundleId", value: bundleID))
        }
        return try? await fetch("lookup", items).first
    }

    private static func fetch(_ path: String, _ items: [URLQueryItem]) async throws -> [AppSummary] {
        var components = URLComponents(string: "https://itunes.apple.com/\(path)")
        components?.queryItems = items
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError(kind: "search", message: "The App Store search didn't respond. Try again in a moment.")
        }
        return try JSONDecoder().decode(Response.self, from: data).results.map { item in
            AppSummary(
                id: item.trackId,
                bundleId: item.bundleId,
                name: item.trackName,
                developer: item.artistName ?? "",
                artworkURL: item.artworkUrl100.flatMap(URL.init(string:)),
                price: item.formattedPrice ?? "",
                category: item.primaryGenreName,
                rating: item.averageUserRating,
                ratingCount: item.userRatingCount,
                screenshots: item.screenshotUrls?.prefix(3).compactMap { URL(string: $0) }
            )
        }
    }
}

struct AppLibrary {
    private static let favouritesKey = "favouriteApps"
    private static let recentsKey = "recentApps"
    private static let recentLimit = 15

    static func loadFavourites() -> [AppSummary] { load(favouritesKey) }
    static func loadRecents() -> [AppSummary] { load(recentsKey) }

    static func saveFavourites(_ apps: [AppSummary]) { save(apps, favouritesKey) }

    static func addingRecent(_ app: AppSummary, to recents: [AppSummary]) -> [AppSummary] {
        let updated = Array(([app] + recents.filter { $0.id != app.id }).prefix(recentLimit))
        save(updated, recentsKey)
        return updated
    }

    static func clearRecents() { save([], recentsKey) }

    private static func load(_ key: String) -> [AppSummary] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([AppSummary].self, from: data)) ?? []
    }

    private static func save(_ apps: [AppSummary], _ key: String) {
        if let data = try? JSONEncoder().encode(apps) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
