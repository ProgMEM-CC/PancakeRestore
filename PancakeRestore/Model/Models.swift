import Foundation

struct Account: Decodable, Equatable {
    var email: String
    var name: String
    var storeFront: String
}

struct StoreApp: Decodable, Equatable {
    var id: Int64
    var bundleId: String
    var name: String
    var version: String
    var price: Double
}

struct VersionList: Decodable {
    var app: StoreApp
    var versions: [String]
    var latest: String
}

struct VersionDetails: Codable, Equatable {
    var versionId: String
    var displayVersion: String
    var releaseDate: String?

    var date: Date? {
        releaseDate.flatMap { ISO8601DateFormatter().date(from: $0) }
    }
}

struct DownloadedPackage: Decodable {
    var path: String
    var bundleId: String
    var displayVersion: String
    var build: String?
    var name: String
}

// The developer page opened from a product page's DEVELOPER cell.
struct DeveloperPage: Identifiable, Equatable {
    var name: String
    var apps: [AppSummary]

    var id: String { name }
}

struct AppQuery: Encodable, Equatable {
    var appId: Int64 = 0
    var bundleId: String = ""
    var platform: String

    init(appId: Int64, bundleId: String, platform: String) {
        self.appId = appId
        self.bundleId = bundleId
        self.platform = platform
    }

    init?(_ text: String, platform: String) {
        self.init(appId: 0, bundleId: "", platform: platform)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let range = trimmed.range(of: #"id(\d+)"#, options: .regularExpression),
           trimmed.contains("apple.com"),
           let id = Int64(trimmed[range].dropFirst(2)) {
            appId = id
        } else if let id = Int64(trimmed) {
            appId = id
        } else if trimmed.contains("."), !trimmed.contains(" "), !trimmed.contains("/") {
            bundleId = trimmed
        } else {
            return nil
        }
    }
}

struct VersionQuery: Encodable {
    var appId: Int64
    var bundleId: String
    var platform: String
    var versionId: String
}

struct DownloadRequest: Encodable {
    var appId: Int64
    var bundleId: String
    var platform: String
    var versionId: String
    var outputDirectory: String
}

struct DownloaderSettings: Encodable {
    var parallel: Bool
    var splitParts: Int
}

struct LoginRequest: Encodable {
    var email: String
    var password: String
    var code: String
    var rememberPassword: Bool
}

struct VersionCache: Sendable {
    private var directory: URL {
        URL.applicationSupportDirectory.appending(path: "version-cache", directoryHint: .isDirectory)
    }

    func load(appID: Int64) -> [String: VersionDetails] {
        let file = directory.appending(path: "\(appID).json")
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: VersionDetails].self, from: data)) ?? [:]
    }

    func store(_ details: [String: VersionDetails], appID: Int64) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(details) else { return }
        try? data.write(to: directory.appending(path: "\(appID).json"), options: .atomic)
    }

    // Offered in Settings › Troubleshooting: drops every remembered version
    // date so they refill from the servers.
    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}

enum QuickHistory {
    static func fetch(appID: Int64) async throws -> [VersionDetails] {
        guard let url = URL(string: "https://apis.bilin.eu.org/history/\(appID)") else { return [] }
        var request = URLRequest(url: url)
        // The community server normally answers in well under a second; a
        // long timeout here would hold the product page hostage when the
        // service is down, so the wait stays short and Apple takes over.
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CoreError(kind: "quickHistory", message: "The history service answered HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["data"] as? [[String: Any]] else {
            throw CoreError(kind: "quickHistory", message: "The history service sent something unexpected.")
        }
        return rows.compactMap { row in
            guard let id = row["external_identifier"].map({ "\($0)" }),
                  let version = row["bundle_version"].map({ "\($0)" }) else { return nil }
            let date = ["created_at", "release_date", "date"].lazy.compactMap { row[$0] as? String }.first
            return VersionDetails(versionId: id, displayVersion: version, releaseDate: date.flatMap(normaliseDate))
        }
    }

    private static func normaliseDate(_ text: String) -> String? {
        if ISO8601DateFormatter().date(from: text) != nil { return text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return ISO8601DateFormatter().string(from: date) }
        }
        return nil
    }
}
