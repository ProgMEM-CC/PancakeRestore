import Foundation
import UIKit

// The UI-facing state for the TestFlight tab.
//
// Every network step runs inside the Go core, which implements Apple's real
// TestFlight protocol (session authenticate, public-link resolve/accept with
// the signed-in Apple ID, the enrolled-beta catalog, and the FairPlay download
// authorisation + package fetch). The store here only marshals calls, progress
// and persistence — the same split the store tab uses for App Store downloads.
@MainActor
final class TestFlightStore: ObservableObject {
    static let shared = TestFlightStore()

    private static let betasKey = "testFlightBetas"

    // The betas joined with the signed-in Apple ID, newest first, persisted.
    @Published private(set) var betas: [TFBetaApp] {
        didSet { Self.save(betas) }
    }

    // The invite being worked right now, and its outcome.
    @Published var joining = false
    @Published var joinError: String?
    @Published var joinedMessage: String?
    // The preview of the last resolved invite, kept so the row can show what
    // the code points at before and after the join.
    @Published private(set) var lastPreview: TFInvitePreview?

    // The enrolled-beta catalog.
    @Published private(set) var loadingList = false
    @Published private(set) var listError: String?
    @Published private(set) var listRefreshedAt: Date?

    // appId -> live download progress. Per-app so a running download never
    // re-renders the whole list.
    @Published private(set) var progress: [Int64: CoreProgress] = [:]
    // appId -> the finished .ipa of the most recent download, waiting for Install.
    @Published private(set) var downloaded: [Int64: TFDownloadedPackage] = [:]
    @Published var downloadError: (appId: Int64, message: String)?

    // bundle ID -> artwork, filled from Apple's public lookup as rows appear.
    @Published private(set) var artwork: [String: URL] = [:]

    private let core = StoreCore.shared
    private var downloadOperations: [Int64: StoreCore.Operation] = [:]
    private var downloadPollers: [Int64: ProgressPoller] = [:]
    private var artworkTasks: [String: Task<Void, Never>] = [:]

    init() {
        betas = Self.load()
    }

    // MARK: Invites

    // Joins a public invite code (or full /join/ link) with the signed-in
    // Apple ID: the core resolves the link, refuses nicely when the beta is
    // full or closed, accepts the invite, and returns the beta with its
    // active build.
    func join(_ rawCode: String) async {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !joining else { return }
        joining = true
        joinError = nil
        joinedMessage = nil
        defer { joining = false }

        do {
            let app = try await core.call("testflightJoin", TFJoinRequest(code: code), as: TFBetaApp.self)
            lastPreview = TFInvitePreview(
                code: code, status: "OPEN", appId: app.appId, name: app.name,
                developer: app.developer, compatible: true, compatibilityMessage: nil, platforms: nil)

            if let index = betas.firstIndex(where: { $0.appId == app.appId }) {
                betas[index] = app
            } else {
                betas.insert(app, at: 0)
            }

            joinedMessage = "Joined \(app.name). The beta's builds are ready below."
            Haptics.success()
            ConsoleLog.shared.add("TestFlight: joined \(app.name) with this Apple ID")
        } catch let error as CoreError {
            Haptics.warning()
            joinError = Self.presentable(error)
        } catch {
            Haptics.warning()
            joinError = error.localizedDescription
        }
    }

    // MARK: Enrolled-betas list

    func refreshApps() async {
        guard !loadingList else { return }
        loadingList = true
        listError = nil
        defer { loadingList = false }

        do {
            let list = try await core.call("testflightApps", Empty(), as: TFBetaList.self)
            var merged: [TFBetaApp] = []
            var seen = Set<Int64>()
            for app in list.apps where seen.insert(app.appId).inserted {
                merged.append(app)
            }
            // Betas joined in this session stay listed even if Apple's catalog
            // lags a moment behind the join.
            for app in betas where !seen.contains(app.appId) {
                merged.append(app)
            }
            betas = Self.sorted(merged)
            listRefreshedAt = Date()
        } catch let error as CoreError where error.kind == "notSignedIn" {
            listError = nil
        } catch let error as CoreError {
            listError = Self.presentable(error)
        } catch {
            listError = error.localizedDescription
        }
    }

    func clearListError() {
        listError = nil
        joinError = nil
    }

    func clearJoinOutcome() {
        joinError = nil
        joinedMessage = nil
        lastPreview = nil
    }

    func clearDownloadError() {
        downloadError = nil
    }

    func remove(_ app: TFBetaApp) {
        cancelDownload(app)
        downloaded[app.appId] = nil
        betas.removeAll { $0.appId == app.appId }
    }

    // MARK: Artwork

    // Fills the row icon from Apple's public lookup by app ID. TestFlight's
    // own catalog only carries templated icon sets behind authentication; the
    // public artwork is the same asset and needs no session.
    func loadArtwork(for app: TFBetaApp) {
        let key = app.bundleId ?? app.id
        guard artwork[key] == nil, artworkTasks[key] == nil, app.appId > 0 else { return }

        let region = UserDefaults.standard.string(forKey: "storeRegion") ?? "us"
        artworkTasks[key] = Task { [weak self] in
            let summary = await AppDirectory.lookup(appID: app.appId, bundleID: "", region: region)
            self?.artworkResolved(key: key, url: summary?.artworkURL)
        }
    }

    private func artworkResolved(key: String, url: URL?) {
        guard !Task.isCancelled else { return }
        if let url {
            artwork[key] = url
        }
        artworkTasks[key] = nil
    }

    func artworkURL(for app: TFBetaApp) -> URL? {
        let key = app.bundleId ?? app.id
        return artwork[key]
    }

    // MARK: Downloads

    func download(_ app: TFBetaApp) {
        guard let build = app.build, build.isActive else { return }
        guard downloadOperations[app.appId] == nil else { return }
        downloadError = nil

        let operation = StoreCore.Operation()
        downloadOperations[app.appId] = operation
        progress[app.appId] = CoreProgress(phase: "preparing", done: 0, total: 0)

        let poller = ProgressPoller()
        poller.start(operation) { [weak self] current, _ in
            self?.progress[app.appId] = current
        }

        let request = TFDownloadRequest(
            appId: app.appId,
            buildId: build.buildId,
            outputDirectory: AppModel.downloadsDirectory.path(percentEncoded: false))

        let background = UIApplication.shared.beginBackgroundTask(withName: "TestFlight download") {
            operation.cancel()
        }

        Task { [weak self] in
            defer {
                UIApplication.shared.endBackgroundTask(background)
                poller.stop()
            }

            guard let self else { return }

            do {
                let package = try await self.core.call(
                    "testflightDownload", request, as: TFDownloadedPackage.self, operation: operation)
                self.finishDownload(app, package: package)
            } catch is CancellationError {
                self.finishDownloadCleanup(app)
            } catch let error as CoreError {
                self.failDownload(app, Self.presentable(error))
            } catch {
                self.failDownload(app, error.localizedDescription)
            }
        }

        downloadPollers[app.appId] = poller
    }

    private func finishDownload(_ app: TFBetaApp, package: TFDownloadedPackage) {
        downloaded[app.appId] = package
        progress[app.appId] = nil
        Haptics.success()
        ConsoleLog.shared.add("TestFlight: downloaded \(package.name) \(package.displayVersion)")
        NotificationCenter.default.post(name: .pancakeDownloadsChanged, object: nil)
        finishDownloadCleanup(app)
    }

    private func finishDownloadCleanup(_ app: TFBetaApp) {
        progress[app.appId] = nil
        downloadOperations[app.appId] = nil
        downloadPollers[app.appId] = nil
    }

    private func failDownload(_ app: TFBetaApp, _ message: String) {
        progress[app.appId] = nil
        downloadError = (app.appId, message)
        Haptics.warning()
        finishDownloadCleanup(app)
    }

    func cancelDownload(_ app: TFBetaApp) {
        downloadOperations[app.appId]?.cancel()
        downloadOperations[app.appId] = nil
        downloadPollers[app.appId]?.stop()
        downloadPollers[app.appId] = nil
        progress[app.appId] = nil
    }

    // Hands the finished .ipa to the local OTA install server, exactly like
    // the store tab's INSTALL pill. The install records the bundle in the
    // ledger, so the pill flips to OPEN.
    func install(_ app: TFBetaApp) {
        guard let package = downloaded[app.appId] else { return }
        do {
            try InstallServer.shared.install(
                ipa: URL(filePath: package.path),
                bundleID: package.bundleId,
                version: package.displayVersion,
                title: package.name.isEmpty ? (app.bundleId ?? app.name) : package.name)
            downloaded[app.appId] = nil
        } catch {
            downloadError = (app.appId, error.localizedDescription)
        }
    }

    func isDownloading(_ app: TFBetaApp) -> Bool {
        downloadOperations[app.appId] != nil
    }

    // MARK: Helpers

    static func sorted(_ apps: [TFBetaApp]) -> [TFBetaApp] {
        apps.sorted { lhs, rhs in
            if lhs.isTesting != rhs.isTesting { return lhs.isTesting }
            let left = lhs.build?.releaseDate ?? ""
            let right = rhs.build?.releaseDate ?? ""
            if left != right { return left > right }
            return lhs.name.caseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // Turns core errors into short, human sentences for the tab.
    static func presentable(_ error: CoreError) -> String {
        switch error.kind {
        case "notSignedIn":
            "Sign in with your Apple ID first — TestFlight uses the same account as the store tab."
        case "passwordTokenExpired":
            "Apple ended your session. Sign in again, then try TestFlight again."
        case "keychainCorrupt":
            error.errorDescription ?? error.message
        default:
            error.errorDescription ?? error.message
        }
    }

    // MARK: Persistence

    private static func load() -> [TFBetaApp] {
        guard let data = UserDefaults.standard.data(forKey: betasKey) else { return [] }
        return (try? JSONDecoder().decode([TFBetaApp].self, from: data)) ?? []
    }

    private static func save(_ betas: [TFBetaApp]) {
        if let data = try? JSONEncoder().encode(betas) {
            UserDefaults.standard.set(data, forKey: betasKey)
        }
    }
}

// MARK: - Core request types

extension Notification.Name {
    // Fired when a TestFlight download lands in the shared IPAs directory,
    // so the Downloads list reloads without holding a reference to AppModel.
    static let pancakeDownloadsChanged = Notification.Name("pancakerestore.downloadsChanged")
}

struct TFJoinRequest: Encodable {
    var code: String
}

struct TFDownloadRequest: Encodable {
    var appId: Int64
    var buildId: Int64
    var outputDirectory: String
}
