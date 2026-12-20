import Foundation
import UIKit

enum AppTab: Hashable {
    case today, games, apps, downgrade, testflight, downloads, console, settings
}

// The sheet that opens from the profile button in the store's top corner,
// like the App Store's account page: downloads, console and settings live
// here instead of taking up tab bar slots.
enum StoreSheet: String, Identifiable, Hashable {
    case account, downloads, console, settings

    var id: String { rawValue }
}

// App Store style licence handling: after opening an app, this tells whether
// the Apple ID already owns it (like the App Store's "purchased" detection)
// or whether the GET button has to acquire the licence first (free apps only).
enum LicenceState: Equatable {
    case owned
    case needed(free: Bool)
}

// Which server builds the version selector's list. The community server
// answers almost instantly, so it is contacted before Apple's slower official
// list; Apple's list is authoritative and also performs the licence check.
enum VersionServer: String, CaseIterable, Identifiable {
    case automatic, community, apple

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Automatic (recommended)"
        case .community: "Community server"
        case .apple: "Apple (official)"
        }
    }

    var footer: String {
        switch self {
        case .automatic:
            return "The fast community version server fills the version list first, then Apple's official list confirms it and checks the licence."
        case .community:
            return "Only the fast community version server lists versions. Apple is contacted when a download starts, which is where the licence is checked."
        case .apple:
            return "Only Apple's official version list. Slower to load, but always authoritative."
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var tab = AppTab.today
    @Published var downloadsRevision = 0
    @Published var importError: String?
    // The sheet opened from the profile button (or after an import lands).
    @Published var sheet: StoreSheet?
    // The app whose GET pill is working right now, so the row shows a
    // spinner in place of the button.
    @Published var directWorking: Int64?
    // One message shown by the root alert: direct GET problems and install
    // failures that happen outside any single page.
    @Published var storeAlert: String?
    // Apps by the same developer as the opened app, for the product page's
    // "More by …" carousel.
    @Published var moreByDeveloper: [AppSummary] = []

    // The developer page the product page's DEVELOPER cell opens: the
    // developer's name plus their apps, found with Apple's public search.
    @Published var developer: DeveloperPage?
    @Published var loadingDeveloper = false

    @Published var account: Account?
    @Published var checkedAccount = false
    @Published var signingIn = false
    @Published var needsCode = false
    @Published var loginError: String?

    @Published var query = ""
    @Published var searchResults: [AppSummary] = []
    @Published var searching = false
    // The text the current results belong to. Typing anything else clears
    // the results so the live suggestions take over, like the store's
    // search switching from results back to suggestions.
    @Published private(set) var submittedQuery = ""
    // Live suggestions while the user types, like the App Store's search:
    // a debounced lookup that fills the suggestion rows without waiting for
    // the search button.
    @Published var suggestions: [AppSummary] = []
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
    // Which server lists an app's versions. Applies the next time an app is
    // opened; a change here never interrupts an app page already on screen.
    @Published var versionServer = VersionServer(rawValue: UserDefaults.standard.string(forKey: "versionServer") ?? "") ?? .automatic {
        didSet {
            UserDefaults.standard.set(versionServer.rawValue, forKey: "versionServer")
        }
    }
    // True while the version selector's list came from the community server,
    // so the history view can say where its numbers and dates came from.
    @Published var versionsFromCommunity = false
    @Published var keychainCorrupt = false

    private let core = StoreCore.shared
    private var detailsWorker: Task<Void, Never>?
    private var detailsToken = UUID()
    private var visibleRows: Set<String> = []
    private var checkedDetails: Set<String> = []
    private let versionCache = VersionCache()
    private var downloadOperation: StoreCore.Operation?
    private var productInfoToken = UUID()
    // The in-flight Apple version lookup for the app being opened; cancelled
    // when another app is opened, so a slow answer can never land on the
    // wrong app's page.
    private var versionsTask: Task<VersionList, Error>?
    private var suggestTask: Task<Void, Never>?

    static var downloadsDirectory: URL {
        URL.documentsDirectory.appending(path: "IPAs", directoryHint: .isDirectory)
    }

    var platform: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    func refreshAccount() async {
        // One retry: the very first call can land while the device is still
        // settling after unlock, and a transient failure must never look like
        // a signed-out session (which would show the sign-in form again).
        for attempt in 0..<2 {
            do {
                account = try await core.call("accountInfo", as: Account.self)
                keychainCorrupt = false
                checkedAccount = true
                return
            } catch let error as CoreError where error.kind == "keychainCorrupt" {
                // The core's sign-in data can no longer be decrypted (for
                // example after a backup restore). Show the sign-in form with
                // its repair button instead of a plain, misleading one.
                keychainCorrupt = true
                account = nil
                checkedAccount = true
                return
            } catch {
                if attempt == 0 {
                    try? await Task.sleep(for: .seconds(1))
                    continue
                }
                account = nil
                checkedAccount = true
                return
            }
        }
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

        // Watchdog: sign-in normally reports its phase and byte counts many
        // times a second. When nothing changes for 90 seconds the request has
        // died — usually a stalled connection to Apple — so it is cancelled
        // and explained, instead of spinning on "waiting" forever.
        let stalled = FlagBox()
        let watchdog = Task { [weak store = DownloadProgressStore.shared] in
            var last = store?.signIn
            var lastChange = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let store else { return }
                if store.signIn != last {
                    last = store.signIn
                    lastChange = Date()
                } else if Date().timeIntervalSince(lastChange) > 90, store.signIn.phase != "idle" {
                    operation.cancel()
                    stalled.value = true
                    return
                }
            }
        }
        defer {
            watchdog.cancel()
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
        } catch let error as CoreError where error.kind == "cancelled" {
            loginError = stalled.value
                ? "Apple's servers stopped responding during sign-in. Check the connection, then try again — what was already downloaded is kept."
                : "Cancelled."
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
        suggestions = []
        suggestTask?.cancel()
        suggestTask = nil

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
            submittedQuery = text
            if searchResults.isEmpty {
                searchError = "No apps found for \"\(text)\" in the \(StoreRegion.name(for: region)) App Store."
            }
        } catch {
            searchError = error.localizedDescription
        }
    }

    // Live suggestions while the user types: a short debounce, then a normal
    // App Store search fills the rows. Anything already on screen (results,
    // a pushed app page) hides them, and a cancelled keystroke cancels the
    // request.
    func suggest() {
        suggestTask?.cancel()
        suggestTask = nil
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2, AppQuery(text, platform: platform) == nil else {
            if !suggestions.isEmpty { suggestions = [] }
            return
        }
        // Typing past the submitted query hands the page back to the
        // suggestion rows, exactly like the store's search.
        if text != submittedQuery, !searchResults.isEmpty {
            searchResults = []
        }
        suggestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let results = (try? await AppDirectory.search(text, region: self?.region ?? "US", platform: self?.platform ?? "iphone")) ?? []
            guard !Task.isCancelled else { return }
            self?.suggestions = results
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
        // A previous app's version lookup must never answer after a newer one
        // has started, so it is cancelled here as well.
        versionsTask?.cancel()
        versionsTask = nil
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
        openedSource = source
        licenceState = nil
        licenceError = nil
        versionsFromCommunity = false
        moreByDeveloper = []
        defer { loadingVersions = false }
        Task { await loadProductInfo(summary) }

        let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)

        // Apple's official list starts right now, at the same time as the
        // community server below: it is the slower call, and starting it first
        // means the licence check (owned vs GET) finishes as early as possible.
        let appleTask: Task<VersionList, Error>? = versionServer == .community
            ? nil
            : Task { try await fetchVersions(request) }
        versionsTask = appleTask

        // The community version server answers almost instantly, so its
        // history fills the version selector while Apple is still answering.
        if versionServer != .apple, summary.id != 0 {
            do {
                let quick = try await QuickHistory.fetch(appID: summary.id)
                guard selected?.id == summary.id else { return }
                if !quick.isEmpty {
                    applyQuickHistory(quick, summary: summary)
                }
            } catch {
                ConsoleLog.shared.add(.warn, "Version server unavailable, loading from Apple instead: \(error.localizedDescription)")
            }
        }

        guard selected?.id == summary.id else { return }

        if versionServer == .community {
            // Community-only mode skips Apple's slower list entirely; the
            // licence is checked when a download starts. The button shows GET
            // like the App Store does for an app that isn't (known to be)
            // owned — tapping it acquires the licence and downloads.
            if licenceState == nil {
                licenceState = .needed(free: summary.isFreeApp)
            }
            pumpDetails()
            return
        }

        guard let appleTask else { return }
        do {
            let list = try await appleTask.value
            guard selected?.id == summary.id else { return }
            app = list.app
            latestVersionID = list.latest
            versionIDs = list.versions.reversed()
            // Apple's authoritative list replaces the community server's, so
            // the history header no longer credits the version server.
            versionsFromCommunity = false
            // applyQuickHistory already wrote the community server's entries
            // into the on-device cache, so loading it back brings them along.
            details = versionCache.load(appID: list.app.id)
            let cached = versionIDs.filter { details[$0] != nil }.count
            ConsoleLog.shared.add("\(summary.title): \(versionIDs.count) versions, \(cached) already known on this device")
            // The Apple ID can see the version list, so it owns the app: the
            // App Store calls this "purchased". Downgrade options stay on.
            licenceState = .owned
            pumpDetails()
        } catch is CancellationError {
            return
        } catch let error as CoreError where error.kind == "licenseRequired" {
            guard selected?.id == summary.id else { return }
            // The Apple ID never got this app. Instead of an error, show the
            // App Store's GET button (free apps) so the licence is one tap away.
            licenceState = .needed(free: summary.isFreeApp)
            ConsoleLog.shared.add(.warn, "\(summary.title): this Apple ID has no licence for it yet; tap GET to get it (free apps only)")
        } catch {
            guard selected?.id == summary.id else { return }
            // The version selector may already be showing the community
            // server's list, so only report an error when nothing is shown.
            if versionIDs.isEmpty {
                searchError = error.localizedDescription
            } else {
                ConsoleLog.shared.add(.warn, "Apple's official list failed: \(error.localizedDescription)")
            }
        }
        versionsTask = nil
    }

    // Applies the community server's history to the version selector at once,
    // so the list is ready before Apple's slower official call has answered.
    private func applyQuickHistory(_ entries: [VersionDetails], summary: AppSummary) {
        var seen = Set<String>()
        let sorted = entries
            .filter { seen.insert($0.versionId).inserted }
            .sorted { lhs, rhs in
                switch (lhs.date, rhs.date) {
                case let (left?, right?) where left != right: return left > right
                case (.some, .none): return true
                case (.none, .some): return false
                default: return false
                }
            }
        // Versions already known on this device stay listed even when the
        // community server doesn't mention them.
        var merged = sorted
        let known = versionCache.load(appID: summary.id)
        for (id, info) in known where merged.first(where: { $0.versionId == id }) == nil {
            merged.append(info)
        }
        details = [:]
        for entry in merged { details[entry.versionId] = entry }
        versionIDs = merged.map(\.versionId)
        latestVersionID = versionIDs.first ?? ""
        app = StoreApp(
            id: summary.id,
            bundleId: summary.bundleId,
            name: summary.title,
            version: sorted.first?.displayVersion ?? "",
            price: 0)
        versionsFromCommunity = true
        loadingVersions = false
        versionCache.store(details, appID: summary.id)
        ConsoleLog.shared.add("\(summary.title): \(versionIDs.count) versions from the version server, ready")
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
        guard productInfoToken == token, selected?.id == summary.id, let info else { return }
        productInfo = info
        await loadMoreByDeveloper(info, summary: summary)
    }

    // "More by …": other apps from the same developer, found with Apple's
    // public search and kept only when the developer name matches exactly.
    private func loadMoreByDeveloper(_ info: AppDetails, summary: AppSummary) async {
        let developer = info.developer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !developer.isEmpty, developer.count <= 60 else { return }
        let results = (try? await AppDirectory.search(developer, region: region, platform: platform)) ?? []
        guard selected?.id == summary.id else { return }
        moreByDeveloper = results.filter { app in
            app.id != summary.id
                && app.developer.caseInsensitiveCompare(developer) == .orderedSame
        }
        .prefix(10)
        .map { $0 }
    }

    // The product page's DEVELOPER cell: opens the developer's own page,
    // filled with their apps from Apple's public search (the name-match
    // filter keeps wrong-guess results out, exactly like "More by …").
    func openDeveloper(name: String) async {
        let developer = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !developer.isEmpty, loadingDeveloper == false else { return }
        loadingDeveloper = true
        defer { loadingDeveloper = false }

        // The page opens at once with the name; the rows fill in as the
        // search answers, the way the store's artist page does.
        developer = DeveloperPage(name: developer, apps: [])

        let results = (try? await AppDirectory.search(developer, region: region, platform: platform)) ?? []
        guard self.developer?.name == developer else { return }
        self.developer?.apps = results.filter { app in
            app.developer.caseInsensitiveCompare(developer) == .orderedSame
        }
    }

    func closeDeveloper() {
        developer = nil
        loadingDeveloper = false
    }

    private func fetchVersions(_ request: AppQuery) async throws -> VersionList {
        try await core.call("listVersions", request, as: VersionList.self)
    }

    // The App Store's GET button: acquires the licence for a free app the
    // Apple ID has never downloaded, then loads the versions so the downgrade
    // options stay available. Paid apps are never bought.
    //
    // The working state is tracked in directWorking (the same flag the store
    // rows' GET pill uses), which deliberately survives closeApp: leaving the
    // page mid-GET must not make the pill look idle while the work continues,
    // and a re-entry shows the spinner until the operation really finishes.
    func getLicence() async {
        guard let summary = selected, directWorking == nil, !acquiringLicence else { return }
        acquiringLicence = true
        directWorking = summary.id
        licenceError = nil
        defer {
            acquiringLicence = false
            directWorking = nil
        }
        do {
            let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)
            _ = try await core.call("getLicence", request, as: Empty.self)
            ConsoleLog.shared.add("\(summary.title): licence acquired, loading versions")

            if versionServer == .community {
                // Apple's list is skipped in this mode, so the newest version
                // ID comes from the fast server and the download starts right
                // away — exactly what the store's Get button does.
                if let latest = await newestQuickVersionID(for: summary) {
                    if app?.id != summary.id {
                        app = StoreApp(id: summary.id, bundleId: summary.bundleId, name: summary.title, version: "", price: 0)
                    }
                    latestVersionID = latest
                    await download(versionID: latest)
                } else {
                    await open(summary, source: openedSource)
                }
                return
            }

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

    // The newest version from the fast community server, newest release first.
    private func newestQuickVersionID(for summary: AppSummary) async -> String? {
        guard summary.id != 0 else { return nil }
        let entries = (try? await QuickHistory.fetch(appID: summary.id)) ?? []
        let sorted = entries.sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (left?, right?): return left > right
            case (.some, .none): return true
            default: return false
            }
        }
        return sorted.first?.versionId
    }

    // The GET pill on search results and charts: behaves exactly like the
    // App Store's Get button. It never opens a page — it gets the licence
    // (free apps) and brings the newest version down right away, with the
    // progress ring appearing on the row that started it.
    func getDirect(_ summary: AppSummary) async {
        guard downloading == nil, directWorking == nil else { return }
        directWorking = summary.id
        defer { directWorking = nil }
        let request = AppQuery(appId: summary.id, bundleId: summary.bundleId, platform: platform)

        do {
            _ = try await core.call("getLicence", request, as: Empty.self)
            ConsoleLog.shared.add("\(summary.title): licence acquired")
        } catch let error as CoreError {
            switch error.kind {
            case "passwordTokenExpired":
                storeAlert = "Apple ended your session. Sign in again, then tap GET."
                account = nil
            case "licenseRequired":
                storeAlert = "This app costs money. Get it once from the App Store with this Apple ID; PancakeRestore never buys paid apps."
            default:
                storeAlert = error.errorDescription ?? error.localizedDescription
            }
            return
        } catch {
            storeAlert = error.localizedDescription
            return
        }

        // The newest version ID: the fast community server answers first,
        // Apple's official list is the fallback.
        var latest = ""
        if summary.id != 0 {
            latest = await newestQuickVersionID(for: summary) ?? ""
        }
        if latest.isEmpty, let list = try? await core.call("listVersions", request, as: VersionList.self) {
            latest = list.latest
            if app?.id != summary.id {
                app = list.app
                versionIDs = list.versions.reversed()
                details = versionCache.load(appID: list.app.id)
                latestVersionID = list.latest
            }
        }
        guard !latest.isEmpty else {
            storeAlert = "Couldn't find the newest version of \(summary.title). Open the app's page and pick a version."
            return
        }

        // Another page opened while the licence was being fetched: don't
        // hijack its version list, just tell the user the licence is ready.
        guard selected == nil || selected?.id == summary.id else {
            storeAlert = "\(summary.title)'s licence is ready. Open the app's page and pick a version."
            return
        }
        if app?.id != summary.id {
            app = StoreApp(id: summary.id, bundleId: summary.bundleId, name: summary.title, version: "", price: 0)
            versionIDs = []
            details = [:]
            latestVersionID = latest
        }
        recents = AppLibrary.addingRecent(summary, to: recents)
        ConsoleLog.shared.add("\(summary.title): downloading the newest version, straight from GET")
        await download(versionID: latest)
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
        versionsTask?.cancel()
        versionsTask = nil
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
        versionsFromCommunity = false
        moreByDeveloper = []
        // The developer page is pushed on top of the product page; leaving
        // the product page closes it with everything else.
        developer = nil
        loadingDeveloper = false
    }

    func clearSearch() {
        query = ""
        searchResults = []
        submittedQuery = ""
        suggestions = []
        searchError = nil
        suggestTask?.cancel()
        suggestTask = nil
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

    // Pull-to-refresh on the product page: fills in anything new without
    // blanking the page the way reopening would.
    func refreshCurrentApp() async {
        guard let summary = selected, downloading == nil else { return }
        Task { await loadProductInfo(summary) }
        if versionIDs.isEmpty {
            await open(summary, source: openedSource)
            return
        }
        if versionServer != .apple, summary.id != 0,
           let entries = try? await QuickHistory.fetch(appID: summary.id) {
            var added = 0
            for entry in entries where details[entry.versionId] == nil {
                details[entry.versionId] = entry
                added += 1
            }
            if added > 0 {
                versionCache.store(details, appID: summary.id)
                ConsoleLog.shared.add("Version server: filled in \(added) more versions for \(summary.title)")
            }
        }
        pumpDetails()
    }

    func clearVersionCache() {
        versionCache.clear()
        details = [:]
        checkedDetails = []
        if !versionIDs.isEmpty {
            ConsoleLog.shared.add("Cleared the version cache; dates refill as you scroll")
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
                sheet = .downloads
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
            sheet = .downloads
        } catch {
            importError = "Couldn't add that IPA: \(error.localizedDescription)"
            sheet = .downloads
        }
    }
}

// A mutable boolean the sign-in watchdog shares with the sign-in call.
private final class FlagBox: @unchecked Sendable {
    var value = false
}
