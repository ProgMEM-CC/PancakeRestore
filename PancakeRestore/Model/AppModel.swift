import Foundation
import UIKit

enum AppTab: Hashable {
    case downgrade, downloads, console, settings
}

// App Store style licence handling: after opening an app, this tells whether
// the Apple ID already owns it (like the App Store's "purchased" detection)
// or whether the GET button has to acquire the licence first (free apps only).
enum LicenceState: Equatable {
    case owned
    case needed(free: Bool)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var tab = AppTab.downgrade
    @Published var downloadsRevision = 0
    @Published var importError: String?

    @Published var account: Account?
    @Published var checkedAccount = false
    @Published var signingIn = false
    @Published var needsCode = false
    @Published var loginError: String?

    @Published var query = ""
    @Published var searchResults: [AppSummary] = []
    @Published var searching = false
    @Published var selected: AppSummary?
    @Published var manualApp: AppSummary?
    @Published var favourites = AppLibrary.loadFavourites()
    @Published var recents = AppLibrary.loadRecents()
    @Published var region = UserDefaults.standard.string(forKey: "storeRegion") ?? StoreRegion.deviceDefault {
        didSet { UserDefaults.standard.set(region, forKey: "storeRegion") }
    }
    @Published var app: StoreApp?
    @Published var versionIDs: [String] = []
    @Published var latestVersionID = ""
    @Published var details: [String: VersionDetails] = [:]
    @Published var loadingVersions = false
    @Published var searchError: String?

    // The App Store product page data (screenshots, description, release
    // notes, ratings), loaded from Apple's lookup for the opened app.
    @Published var productInfo: AppDetails?
    @Published var loadingProductInfo = false

    @Published var downloading: String?
    @Published var downloadError: String?
    @Published var lastDownload: DownloadedPackage?
    @Published var rememberPassword = UserDefaults.standard.object(forKey: "rememberPassword") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(rememberPassword, forKey: "rememberPassword")
            if !rememberPassword {
                Task { [core] in _ = try? await core.call("forgetPassword", as: Empty.self) }
            }
        }
    }
    @Published var licenceState: LicenceState?
    @Published var acquiringLicence = false
    @Published var licenceError: String?
    @Published var openedSource: VersionSource = .server
    @Published var parallelDownload = UserDefaults.standard.object(forKey: "parallelDownload") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(parallelDownload, forKey: "parallelDownload")
            pushDownloaderSettings()
        }
    }
    @Published var downloadSplitParts = UserDefaults.standard.object(forKey: "downloadSplitParts") as? Int ?? 8 {
        didSet {
            UserDefaults.standard.set(min(max(downloadSplitParts, 2), 16), forKey: "downloadSplitParts")
            pushDownloaderSettings()
        }
    }
    @Published var keychainCorrupt = false

    private let core = StoreCore.shared
    private var detailsWorker: Task<Void, Never>?
    private var detailsToken = UUID()
    private var visibleRows: Set<String> = []
    private var checkedDetails: Set<String> = []
    private let versionCache = VersionCache()
    private var downloadOperation: StoreCore.Operation?
    private var productInfoToken = UUID()

    static var downloadsDirectory: URL {
        URL.documentsDirectory.appending(path: "IPAs", directoryHint: .isDirectory)
    }

    var platform: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    func refreshAccount() async {
        account = try? await core.call("accountInfo", as: Account.self)
        checkedAccount = true
    }

    func signIn(email: String, password: String, code: String) async {
        signingIn = true
        loginError = nil
        keychainCorrupt = false
        DownloadProgressStore.shared.signIn = CoreProgress(phase: "preparing", done: 0, total: 0)
        DownloadProgressStore.shared.signInSpeed = 0
        let operation = StoreCore.Operation()
        let poller = ProgressPoller()
        poller.start(operation) { progress, speed in
            DownloadProgressStore.shared.signIn = progress
            DownloadProgressStore.shared.signInSpeed = speed
        }
        defer {
            poller.stop()
            signingIn = false
        }
        do {
            account = try await core.call(
                "login", LoginRequest(email: email, password: password, code: code, rememberPassword: rememberPassword),
                as: Account.self, operation: operation)
            needsCode = false
        } catch let error as CoreError where error.kind == "invalidAuthCode" {
            needsCode = true
            loginError = "That code didn't work or has expired. Check it, or sign in again to get a new one."
        } catch let error as CoreError where error.kind == "authCodeRequired" {
            needsCode = true
            loginError = code.isEmpty
                ? "Enter the 6-digit code Apple just sent to your devices."
                : "That code didn't work. Check it and try again."
        } catch let error as CoreError where error.kind == "keychainCorrupt" {
            keychainCorrupt = true
            loginError = error.localizedDescription
        } catch {
            loginError = error.localizedDescription
        }
    }

    // Removes a keychain.bin that can no longer be decrypted, so sign-in can
    // save again. Offered next to the sign-in error and in Settings.
    func removeKeychainFile() async {
        do {
            _ = try await core.call("resetKeychain", as: Empty.self)
            keychainCorrupt = false
            loginError = nil
            account = nil
            ConsoleLog.shared.add("Removed the damaged keychain file; sign in again")
        } catch {
            loginError = error.localizedDescription
        }
    }

    private func pushDownloaderSettings() {
        let parallel = parallelDownload
        let parts = min(max(downloadSplitParts, 2), 16)

        Task { [core] in
            _ = try? await core.call("configureDownloader", DownloaderSettings(parallel: parallel, splitParts: parts), as: Empty.self)
        }
    }

    func signOut() async {
        _ = try? await core.call("logout", as: Empty.self)
        account = nil
        closeApp()
    }

    func submitQuery() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchError = nil

        if let direct = AppQuery(text, platform: platform) {
            searching = true
            defer { searching = false }
            let found = await AppDirectory.lookup(appID: direct.appId, bundleID: direct.bundleId, region: region)
            choose(found ?? AppSummary(id: direct.appId, bundleId: direct.bundleId, name: "", developer: "", artworkURL: nil, price: ""))
            return
        }

        searching = true
        defer { searching = false }
        do {
            searchResults = try await AppDirectory.search(text, region: region, platform: platform)
            if searchResults.isEmpty {
                searchError = "No apps found for \"\(text)\" in the \(StoreRegion.name(for: region)) App Store."
            }
        } catch {
            searchError = error.localizedDescription
        }
    }

    // Tapping a result opens the product page right away, like tapping an app
    // in the App Store: no prompts, the versions load in the background.
    func choose(_ summary: AppSummary) {
        Task { await open(summary, source: .server) }
    }

    func open(_ summary: AppSummary, source: VersionSource) async {
        if source == .manual {
            try? await Task.sleep(for: .milliseconds(400))
            manualApp = summary
            return
        }
        stopDetails()
        selected = summary
        recents = AppLibrary.addingRecent(summary, to: recents)
        loadingVersions = true
        searchError = nil
        app = nil
        versionIDs = []
        details = [:]
        checkedDetails = []
        productInfo = nil
        defer { loadingVersions = false }
        Task { await loadProductInfo(summary) }

        do {
            openedSource = source
            licenceState = nil
            licenceError = nil
            let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)
            let list = try await fetchVersions(request)
            app = list.app
            latestVersionID = list.latest
            versionIDs = list.versions.reversed()
            details = versionCache.load(appID: list.app.id)
            let cached = versionIDs.filter { details[$0] != nil }.count
            ConsoleLog.shared.add("\(summary.title): \(versionIDs.count) versions, \(cached) already known on this device")
            // The Apple ID can see the version list, so it owns the app: the
            // App Store calls this "purchased". Downgrade options stay on.
            licenceState = .owned
            if source == .server { await loadQuickHistory(appID: list.app.id) }
            pumpDetails()
        } catch let error as CoreError where error.kind == "licenseRequired" {
            // The Apple ID never got this app. Instead of an error, show the
            // App Store's GET button (free apps) so the licence is one tap away.
            licenceState = .needed(free: summary.isFreeApp)
            ConsoleLog.shared.add(.warn, "\(summary.title): this Apple ID has no licence for it yet; tap GET to get it (free apps only)")
        } catch {
            searchError = error.localizedDescription
        }
    }

    // Fills the product page from Apple's public lookup. Works without a
    // licence, so screenshots, description and ratings show up even for apps
    // that still need GET.
    private func loadProductInfo(_ summary: AppSummary) async {
        loadingProductInfo = true
        defer { loadingProductInfo = false }
        let token = UUID()
        productInfoToken = token
        let info = summary.id != 0
            ? await AppDirectory.details(appID: summary.id, region: region)
            : await AppDirectory.details(bundleID: summary.bundleId, region: region)
        guard productInfoToken == token, selected?.id == summary.id else { return }
        productInfo = info
    }

    private func fetchVersions(_ request: AppQuery) async throws -> VersionList {
        try await core.call("listVersions", request, as: VersionList.self)
    }

    // The App Store's GET button: acquires the licence for a free app the
    // Apple ID has never downloaded, then loads the versions so the downgrade
    // options stay available. Paid apps are never bought.
    func getLicence() async {
        guard let summary = selected, !acquiringLicence else { return }
        acquiringLicence = true
        licenceError = nil
        defer { acquiringLicence = false }
        do {
            let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)
            _ = try await core.call("getLicence", request, as: Empty.self)
            ConsoleLog.shared.add("\(summary.title): licence acquired, loading versions")
            await open(summary, source: openedSource)
            // The App Store's Get button starts downloading the app itself;
            // once the licence is in, the newest version comes down at once.
            if licenceState == .owned, !latestVersionID.isEmpty, let app, app.id == summary.id {
                await download(versionID: latestVersionID)
            }
        } catch let error as CoreError where error.kind == "licenseRequired" {
            licenceError = "This app costs money. Get it once from the App Store with this Apple ID; PancakeRestore never buys paid apps."
        } catch let error as CoreError where error.kind == "passwordTokenExpired" {
            licenceError = "Apple ended your session. Sign in again, then tap GET."
            account = nil
        } catch {
            licenceError = error.localizedDescription
        }
    }

    func downloadManually(_ summary: AppSummary, versionID: String) async {
        manualApp = nil
        let id = versionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else {
            searchError = "A version ID is a number, like 863208447."
            return
        }
        stopDetails()
        selected = summary
        recents = AppLibrary.addingRecent(summary, to: recents)
        if app?.id != summary.id {
            app = StoreApp(id: summary.id, bundleId: summary.bundleId, name: summary.name, version: "", price: 0)
            versionIDs = []
            details = [:]
        }
        ConsoleLog.shared.add("\(summary.title): downloading version ID \(id) entered by hand")
        await download(versionID: id)
    }

    // The header button on an owned app: brings down the newest version, the
    // way the App Store's cloud icon does.
    func downloadLatest() async {
        guard downloading == nil, let summary = selected else { return }
        if app == nil || latestVersionID.isEmpty {
            await open(summary, source: openedSource)
        }
        guard !latestVersionID.isEmpty else { return }
        await download(versionID: latestVersionID)
    }

    func closeApp() {
        stopDetails()
        selected = nil
        app = nil
        versionIDs = []
        details = [:]
        checkedDetails = []
        latestVersionID = ""
        lastDownload = nil
        downloadError = nil
        licenceState = nil
        licenceError = nil
        acquiringLicence = false
        productInfo = nil
        productInfoToken = UUID()
    }

    func clearSearch() {
        query = ""
        searchResults = []
        searchError = nil
    }

    func isFavourite(_ summary: AppSummary) -> Bool {
        favourites.contains { $0.id == summary.id }
    }

    func toggleFavourite(_ summary: AppSummary) {
        if isFavourite(summary) {
            favourites.removeAll { $0.id == summary.id }
        } else {
            favourites.insert(summary, at: 0)
        }
        AppLibrary.saveFavourites(favourites)
    }

    func clearRecents() {
        recents = []
        AppLibrary.clearRecents()
    }

    func rowAppeared(_ id: String) {
        visibleRows.insert(id)
        pumpDetails()
    }

    func rowDisappeared(_ id: String) {
        visibleRows.remove(id)
    }

    private func pumpDetails() {
        guard detailsWorker == nil, downloading == nil, let app else { return }
        let platform = platform
        let token = UUID()
        detailsToken = token
        detailsWorker = Task { [core, versionCache] in
            while !Task.isCancelled, let id = self.nextWantedDetail() {
                self.checkedDetails.insert(id)
                let query = VersionQuery(appId: app.id, bundleId: app.bundleId, platform: platform, versionId: id)
                do {
                    var info = try await core.call("versionMetadata", query, as: VersionDetails.self)
                    guard self.app?.id == app.id else { break }
                    if info.displayVersion.isEmpty, let known = self.details[id]?.displayVersion {
                        info.displayVersion = known
                    }
                    self.details[id] = info
                    versionCache.store(self.details, appID: app.id)
                } catch {
                    continue
                }
            }
            if self.detailsToken == token { self.detailsWorker = nil }
        }
    }

    private func nextWantedDetail() -> String? {
        versionIDs.first { visibleRows.contains($0) && details[$0]?.date == nil && !checkedDetails.contains($0) }
    }

    private func stopDetails() {
        detailsWorker?.cancel()
        detailsWorker = nil
        detailsToken = UUID()
    }

    private func loadQuickHistory(appID: Int64) async {
        do {
            let entries = try await QuickHistory.fetch(appID: appID)
            var added = 0
            for entry in entries where details[entry.versionId] == nil && versionIDs.contains(entry.versionId) {
                details[entry.versionId] = entry
                added += 1
            }
            versionCache.store(details, appID: appID)
            ConsoleLog.shared.add("Version server: filled in \(added) versions")
        } catch {
            ConsoleLog.shared.add(.warn, "Version server unavailable, loading from Apple instead: \(error.localizedDescription)")
        }
    }

    var knownYears: [Int] {
        let calendar = Calendar.current
        return Set(details.values.compactMap { $0.date.map { calendar.component(.year, from: $0) } }).sorted(by: >)
    }

    func firstVersion(in year: Int) -> String? {
        let calendar = Calendar.current
        return versionIDs.first { id in
            details[id]?.date.map { calendar.component(.year, from: $0) == year } ?? false
        }
    }

    func download(versionID: String) async {
        guard let app, downloading == nil else { return }
        stopDetails()
        downloading = versionID
        downloadError = nil
        lastDownload = nil

        let operation = StoreCore.Operation()
        downloadOperation = operation
        DownloadProgressStore.shared.download = CoreProgress(phase: "preparing", done: 0, total: 0)
        DownloadProgressStore.shared.downloadSpeed = 0
        let poller = ProgressPoller()
        poller.start(operation) { progress, speed in
            // Progress ticks land in their own store, so only the views that
            // show progress re-render while a download runs and the rest of
            // the interface keeps its place without stuttering.
            DownloadProgressStore.shared.download = progress
            DownloadProgressStore.shared.downloadSpeed = speed
        }

        let request = DownloadRequest(
            appId: app.id,
            bundleId: app.bundleId,
            platform: platform,
            versionId: versionID,
            outputDirectory: Self.downloadsDirectory.path(percentEncoded: false)
        )

        let background = UIApplication.shared.beginBackgroundTask(withName: "PancakeRestore download") {
            operation.cancel()
        }

        do {
            lastDownload = try await core.call("download", request, as: DownloadedPackage.self, operation: operation)
            downloadsRevision += 1
        } catch let error as CoreError where error.kind == "passwordTokenExpired" {
            downloadError = "Apple ended your session. Sign in again to keep downloading."
            account = nil
        } catch let error as CoreError where error.kind == "licenseRequired" {
            licenceState = .needed(free: (app.price <= 0))
            downloadError = "This Apple ID has never downloaded this app. Tap GET to get it first (free apps only), then pick the version again."
        } catch let error as CoreError where error.kind == "keychainCorrupt" {
            keychainCorrupt = true
            downloadError = "The encrypted sign-in data on this device is damaged. Remove the keychain file in Settings › Troubleshooting, then sign in again."
        } catch {
            downloadError = error.localizedDescription
        }

        UIApplication.shared.endBackgroundTask(background)
        poller.stop()
        downloadOperation = nil
        downloading = nil
        pumpDetails()
    }

    func cancelDownload() {
        downloadOperation?.cancel()
    }

    func importIPA(_ url: URL) {
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let directory = Self.downloadsDirectory
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            if url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path {
                tab = .downloads
                return
            }
            let name = url.deletingPathExtension().lastPathComponent
            var target = directory.appending(path: "\(name).ipa")
            var counter = 2
            while manager.fileExists(atPath: target.path(percentEncoded: false)) {
                target = directory.appending(path: "\(name) \(counter).ipa")
                counter += 1
            }
            if url.path(percentEncoded: false).contains("/Documents/Inbox/") {
                try manager.moveItem(at: url, to: target)
            } else {
                try manager.copyItem(at: url, to: target)
            }
            ConsoleLog.shared.add("Added \(target.lastPathComponent) to Downloads")
            downloadsRevision += 1
            tab = .downloads
        } catch {
            importError = "Couldn't add that IPA: \(error.localizedDescription)"
            tab = .downloads
        }
    }
}
