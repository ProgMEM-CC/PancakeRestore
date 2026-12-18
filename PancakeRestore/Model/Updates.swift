import Foundation

struct AppRelease: Decodable, Equatable {
    var tagName: String
    var htmlURL: URL

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }

    var version: String {
        tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    @Published var latest: AppRelease?
    @Published var checking = false
    @Published var failed = false
    @Published private var dismissed = UserDefaults.standard.string(forKey: "dismissedUpdate") ?? ""

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    var available: AppRelease? {
        guard let latest, Self.isNewer(latest.version, than: Self.currentVersion) else { return nil }
        return latest
    }

    var showBanner: Bool {
        guard let available else { return false }
        return available.tagName != dismissed
    }

    func dismiss() {
        guard let available else { return }
        dismissed = available.tagName
        UserDefaults.standard.set(dismissed, forKey: "dismissedUpdate")
    }

    func check() async {
        guard !checking, let url = URL(string: "https://api.github.com/repos/alishat0/PancakeRestore/releases/latest") else { return }
        checking = true
        failed = false
        defer { checking = false }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                failed = true
                return
            }
            latest = try JSONDecoder().decode(AppRelease.self, from: data)
            if let available {
                ConsoleLog.shared.add("PancakeRestore \(available.version) is available (you have \(Self.currentVersion))")
            }
        } catch {
            failed = true
        }
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let left = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let right = installed.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return false
    }
}
