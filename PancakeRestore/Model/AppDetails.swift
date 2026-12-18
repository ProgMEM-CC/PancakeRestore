import Foundation

// The App Store product page data, straight from Apple's iTunes lookup:
// screenshots, description, release notes, ratings, sizes and seller info.
// It loads even for apps this Apple ID has never downloaded, so the product
// page can look exactly like the App Store's while the GET button does its
// licence work separately.
struct AppDetails: Decodable, Equatable {
    var appId: Int64
    var name: String
    var category: String
    var developer: String
    var artwork: URL?
    var screenshots: [URL]
    var description: String
    var whatsNew: String
    var currentVersion: String
    var currentVersionDate: Date?
    var rating: Double?
    var ratingCount: Int?
    var sizeText: String
    var ageRating: String
    var languages: [String]
    var copyright: String
    var price: String
    var minimumOS: String
    var storeURL: URL?

    private enum CodingKeys: String, CodingKey {
        case trackId, trackName, primaryGenreName, sellerName, artistName
        case artworkUrl100, artworkUrl512, screenshotUrls, ipadScreenshots
        case description
        case releaseNotes, version, currentVersionReleaseDate
        case averageUserRating, userRatingCount, fileSizeBytes
        case contentAdvisoryRating, languages, copyright
        case formattedPrice, minimumOsVersion, trackViewUrl
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appId = try container.decode(Int64.self, forKey: .trackId)
        name = try container.decode(String.self, forKey: .trackName)
        category = (try? container.decode(String.self, forKey: .primaryGenreName)) ?? ""
        developer = (try? container.decode(String.self, forKey: .sellerName))
            ?? (try? container.decode(String.self, forKey: .artistName)) ?? ""
        let baseArtwork = (try? container.decode(URL.self, forKey: .artworkUrl512))
            ?? (try? container.decode(URL.self, forKey: .artworkUrl100))
        artwork = baseArtwork?.upgradedArtwork
        let phoneShots = (try? container.decode([URL].self, forKey: .screenshotUrls)) ?? []
        let padShots = (try? container.decode([URL].self, forKey: .ipadScreenshots)) ?? []
        screenshots = phoneShots.isEmpty ? padShots : phoneShots
        description = (try? container.decode(String.self, forKey: .description)) ?? ""
        whatsNew = (try? container.decode(String.self, forKey: .releaseNotes)) ?? ""
        currentVersion = (try? container.decode(String.self, forKey: .version)) ?? ""
        if let stamp = try? container.decode(String.self, forKey: .currentVersionReleaseDate) {
            currentVersionDate = AppDetails.dateFormatter.date(from: stamp)
        } else {
            currentVersionDate = nil
        }
        rating = try? container.decode(Double.self, forKey: .averageUserRating)
        ratingCount = try? container.decode(Int.self, forKey: .userRatingCount)
        let bytes = (try? container.decode(String.self, forKey: .fileSizeBytes)).flatMap(Int64.init)
        sizeText = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        ageRating = (try? container.decode(String.self, forKey: .contentAdvisoryRating)) ?? ""
        languages = (try? container.decode([String].self, forKey: .languages)) ?? []
        copyright = (try? container.decode(String.self, forKey: .copyright)) ?? ""
        price = (try? container.decode(String.self, forKey: .formattedPrice)) ?? ""
        minimumOS = (try? container.decode(String.self, forKey: .minimumOsVersion)) ?? ""
        storeURL = try? container.decode(URL.self, forKey: .trackViewUrl)
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

private extension URL {
    // Apple serves icons at 100x100; swapping the size gives a crisp icon
    // for the product page header.
    var upgradedArtwork: URL {
        guard absoluteString.contains("/100x100bb.jpg"),
              let upgraded = URL(string: absoluteString.replacingOccurrences(of: "/100x100bb.jpg", with: "/512x512bb.jpg"))
        else { return self }
        return upgraded
    }
}

private struct LookupEnvelope<T: Decodable>: Decodable {
    var results: [T]
}

extension AppDirectory {
    // Apple's public lookup: fills the product page without needing a licence.
    static func details(appID: Int64, region: String) async -> AppDetails? {
        let items = [
            URLQueryItem(name: "id", value: String(appID)),
            URLQueryItem(name: "country", value: region.lowercased()),
        ]
        return try? await Self.fetchLookup(items, as: AppDetails.self).first
    }

    static func details(bundleID: String, region: String) async -> AppDetails? {
        let items = [
            URLQueryItem(name: "bundleId", value: bundleID),
            URLQueryItem(name: "country", value: region.lowercased()),
        ]
        return try? await Self.fetchLookup(items, as: AppDetails.self).first
    }

    private static func fetchLookup<T: Decodable>(_ items: [URLQueryItem], as type: T.Type) async throws -> [T] {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = items
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return (try? JSONDecoder().decode(LookupEnvelope<T>.self, from: data).results) ?? []
    }
}
