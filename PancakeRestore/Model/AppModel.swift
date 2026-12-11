import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class AppModel {
    var account: Account?
    var checkedAccount = false
    var signingIn = false
    var needsCode = false
    var loginError: String?
    var signInProgress = CoreProgress(phase: "idle", done: 0, total: 0)
    var signInSpeed: Double = 0

    var query = ""
    var app: StoreApp?
    var versionIDs: [String] = []
    var latestVersionID = ""
    var details: [String: VersionDetails] = [:]
    var loadingVersions = false
    var searchError: String?

    var downloading: String?
    var progress = CoreProgress(phase: "idle", done: 0, total: 0)
    var bytesPerSecond: Double = 0
    var downloadError: String?
    var lastDownload: DownloadedPackage?
    var acquireLicense = UserDefaults.standard.bool(forKey: "acquireLicense") {
        didSet { UserDefaults.standard.set(acquireLicense, forKey: "acquireLicense") }
    }

    private let core = StoreCore.shared
    @ObservationIgnored private var detailsWorker: Task<Void, Never>?
    @ObservationIgnored private var detailsToken = UUID()
    @ObservationIgnored private var visibleRows: Set<String> = []
    @ObservationIgnored private var failedDetails: Set<String> = []
    private let versionCache = VersionCache()
    var quickHistory = UserDefaults.standard.bool(forKey: "quickHistory") {
        didSet { UserDefaults.standard.set(quickHistory, forKey: "quickHistory") }
    }
    @ObservationIgnored private var downloadOperation: StoreCore.Operation?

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
        signInProgress = CoreProgress(phase: "preparing", done: 0, total: 0)
        signInSpeed = 0
        let operation = StoreCore.Operation()
        let poller = ProgressPoller()
        poller.start(operation) { progress, speed in
            self.signInProgress = progress
            self.signInSpeed = speed
        }
        defer {
            poller.stop()
            signingIn = false
        }
        do {
            account = try await core.call(
                "login", LoginRequest(email: email, password: password, code: code),
                as: Account.self, operation: operation)
            needsCode = false
        } catch let error as CoreError where error.kind == "authCodeRequired" {
            needsCode = true
            loginError = code.isEmpty
                ? "Enter the 6-digit code Apple just sent to your devices."
                : "That code didn't work. Check it and try again."
        } catch {
            loginError = error.localizedDescription
        }
    }

    func signOut() async {
        _ = try? await core.call("logout", as: Empty.self)
        account = nil
        app = nil
        versionIDs = []
        details = [:]
    }

    func search() async {
        guard let appQuery = AppQuery(query, platform: platform) else {
            searchError = "Paste an App Store link, an app ID, or a bundle ID such as com.example.app."
            return
        }
        stopDetails()
        loadingVersions = true
        searchError = nil
        app = nil
        versionIDs = []
        details = [:]
        failedDetails = []
        defer { loadingVersions = false }

        do {
            let list = try await core.call("listVersions", appQuery, as: VersionList.self)
            app = list.app
            latestVersionID = list.latest
            versionIDs = list.versions.reversed()
            details = versionCache.load(appID: list.app.id)
            let cached = versionIDs.filter { details[$0] != nil }.count
            ConsoleLog.shared.add("\(list.app.name.isEmpty ? list.app.bundleId : list.app.name): \(versionIDs.count) versions, \(cached) already known on this device")
            if quickHistory { await loadQuickHistory(appID: list.app.id) }
            pumpDetails()
        } catch {
            searchError = error.localizedDescription
        }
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
                let query = VersionQuery(appId: app.id, bundleId: app.bundleId, platform: platform, versionId: id)
                do {
                    let info = try await core.call("versionMetadata", query, as: VersionDetails.self)
                    guard self.app?.id == app.id else { break }
                    self.details[id] = info
                    versionCache.store(self.details, appID: app.id)
                } catch {
                    self.failedDetails.insert(id)
                }
            }
            if self.detailsToken == token { self.detailsWorker = nil }
        }
    }

    private func nextWantedDetail() -> String? {
        versionIDs.first { visibleRows.contains($0) && details[$0] == nil && !failedDetails.contains($0) }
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
            ConsoleLog.shared.add("Quick version history: filled in \(added) versions")
        } catch {
            ConsoleLog.shared.add(.warn, "Quick version history unavailable: \(error.localizedDescription)")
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
        progress = CoreProgress(phase: "preparing", done: 0, total: 0)

        let operation = StoreCore.Operation()
        downloadOperation = operation
        bytesPerSecond = 0
        let poller = ProgressPoller()
        poller.start(operation) { progress, speed in
            self.progress = progress
            self.bytesPerSecond = speed
        }

        let request = DownloadRequest(
            appId: app.id,
            bundleId: app.bundleId,
            platform: platform,
            versionId: versionID,
            outputDirectory: Self.downloadsDirectory.path(percentEncoded: false),
            acquireLicense: acquireLicense
        )

        let background = UIApplication.shared.beginBackgroundTask(withName: "PancakeRestore download") {
            operation.cancel()
        }

        do {
            lastDownload = try await core.call("download", request, as: DownloadedPackage.self, operation: operation)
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
}
