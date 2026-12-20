import Foundation
import UIKit

// The UI-facing state for the TestFlight tab: redeemed betas (persisted),
// the redemption and download flows, and the install hand-off.
//
// The kit's client is built with the app's adapters; the tab observes this
// store, never the kit directly.
@MainActor
final class TestFlightStore: ObservableObject {
    static let shared = TestFlightStore()

    private static let betasKey = "testFlightBetas"

    // The betas joined through redeemed invite codes, newest first.
    @Published private(set) var betas: [TFBetaApp] {
        didSet { Self.save(betas) }
    }

    @Published var redeeming = false
    @Published var redeemError: String?
    @Published var statusText: String?
    // The most recent successful redemption, kept so the "Join in TestFlight"
    // hand-off button has a code to act on.
    @Published private(set) var lastRedemption: TFInviteRedemption?

    // bundle ID -> live download progress for the app being downloaded.
    @Published private(set) var progress: [String: TFDownloadProgress] = [:]
    // bundle ID -> the finished .ipa of the most recent download.
    @Published private(set) var downloaded: [String: TFDownloadedBuild] = [:]
    @Published var downloadError: String?

    // The Apple ID session must exist before anything authenticated runs;
    // the view reads it from the shared AppModel via the environment.
    private let client = TestFlightClient.appClient
    private var downloadTasks: [String: Task<Void, Never>] = [:]

    init() {
        betas = Self.load()
    }

    // MARK: Invite redemption (works today — the public join page is live)

    func redeem(code rawCode: String) async {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !redeeming else { return }
        redeeming = true
        redeemError = nil
        statusText = nil
        defer { redeeming = false }
        do {
            let redemption = try await client.redeem(inviteCode: code)
            lastRedemption = redemption
            if let index = betas.firstIndex(where: { $0.id == redemption.app.id || (!$0.bundleId.isEmpty && $0.bundleId == redemption.app.bundleId) }) {
                var updated = betas[index]
                updated.latestBuild = redemption.app.latestBuild ?? updated.latestBuild
                if updated.iconURL == nil { updated.iconURL = redemption.app.iconURL }
                betas[index] = updated
            } else {
                betas.insert(redemption.app, at: 0)
            }
            statusText = "\(redemption.app.name) is a real, live beta. Joining it with your Apple ID happens in the official TestFlight app — Apple's one authenticated step."
            Haptics.success()
        } catch {
            Haptics.warning()
            redeemError = error.localizedDescription
        }
    }

    // Hands the invite to the official TestFlight app, which is the only
    // client Apple lets actually join a beta with an Apple ID. Falls back to
    // Safari when the app isn't installed.
    func joinInOfficialApp() {
        guard let redemption = lastRedemption else { return }
        let deepLink = TestFlightEndpoint.joinDeepLink(code: redemption.inviteCode)
        UIApplication.shared.open(deepLink) { [webPage = TestFlightEndpoint.joinWebPage(code: redemption.inviteCode)] opened in
            if !opened {
                UIApplication.shared.open(webPage)
            }
        }
    }

    // MARK: Downloads

    func download(_ app: TFBetaApp) {
        guard let build = app.latestBuild, build.isActive else { return }
        guard downloadTasks[app.bundleId] == nil else { return }
        removeError(for: app)

        let directory = AppModel.downloadsDirectory
        let task = Task {
            do {
                let manifest = try await client.buildManifest(for: build)
                for try await event in client.downloadBuild(manifest: manifest, app: app, build: build, into: directory) {
                    switch event {
                    case .progress(let value):
                        progress[app.bundleId] = value
                    case .completed(let finished):
                        downloaded[app.bundleId] = finished
                        progress[app.bundleId] = nil
                        Haptics.success()
                    }
                }
            } catch {
                progress[app.bundleId] = nil
                downloadError = error.localizedDescription
                Haptics.warning()
            }
            downloadTasks[app.bundleId] = nil
        }
        downloadTasks[app.bundleId] = task
    }

    func cancelDownload(_ app: TFBetaApp) {
        downloadTasks[app.bundleId]?.cancel()
        downloadTasks[app.bundleId] = nil
        progress[app.bundleId] = nil
    }

    // Hands the finished .ipa to the local OTA install server.
    func install(_ app: TFBetaApp) async {
        guard let finished = downloaded[app.bundleId] else { return }
        do {
            try await client.install(finished)
        } catch {
            downloadError = error.localizedDescription
        }
    }

    func remove(_ app: TFBetaApp) {
        downloadTasks[app.bundleId]?.cancel()
        downloadTasks[app.bundleId] = nil
        progress[app.bundleId] = nil
        betas.removeAll { $0.bundleId == app.bundleId }
    }

    func removeError(for app: TFBetaApp) {
        downloadError = nil
        redeemError = nil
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
