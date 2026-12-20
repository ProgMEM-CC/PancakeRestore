import Foundation
import UIKit
import Darwin

// Detects whether an app is installed on this device, so the product page can
// show the App Store's OPEN pill for installed apps, a cloud icon for apps the
// Apple ID owns but hasn't installed, and GET for everything else.
//
// iOS has no public "is this app installed" API, so four layers are tried:
//   1. LaunchServices: LSCopyApplicationURLsForBundleIdentifier answers for any
//      bundle ID on the device (dynamically linked, so it also works on hosts
//      where the symbol is missing).
//   2. LSApplicationWorkspace (private): first the bulk installed list, and on
//      systems where Apple dropped those selectors, the per-app
//      applicationForBundleIdentifier: query.
//   3. Apps that were installed from PancakeRestore's own install server.
//   4. A scheme whitelist for the most popular apps via canOpenURL.
//
// The record (3) is only trusted while no system probe contradicts it. When
// every probe is unavailable the app is treated as NOT installed by
// isInstalled(), and verifyInstalled() returns nil so InstallLedger keeps the
// record rather than guessing: a wrong cloud icon is far less annoying than a
// wrong OPEN.
//
// Crash hardening (this file used to kill the app at launch): Swift cannot
// catch NSException — "unrecognized selector sent to instance" unwinds
// straight through Swift frames into std::terminate() and SIGABRT. Every
// dynamic call below is therefore behind BOTH a responds(to:) check (so a
// dropped or renamed selector is simply never performed) AND the
// ObjCRuntimeGuard ObjC try/catch (so anything LS throws internally still
// can't kill the app). A probe that fails degrades to "no answer", never to a
// crash.
enum InstalledApps {
    private static let recordKey = "installedByPancakeRestore"

    // bundle ID -> URL scheme of the most popular apps, used when
    // LaunchServices can't answer.
    private static let schemes: [String: String] = [
        "com.spotify.client": "spotify",
        "com.google.ios.youtube": "youtube",
        "net.whatsapp.WhatsApp": "whatsapp",
        "com.burbn.instagram": "instagram",
        "com.zhiliaoapp.musically": "snssdk1128",
        "com.atebits.Tweetie2": "twitter",
        "com.facebook.Facebook": "fb",
        "com.facebook.Messenger": "fb-messenger",
        "com.netflix.Netflix": "nflx",
        "org.telegram.messenger": "tg",
        "com.HammerAndChisel.discord": "discord",
        "com.toyopagroup.picaboo": "snapchat",
        "com.reddit.Reddit": "reddit",
        "tv.twitch": "twitch",
        "com.pinterest": "pinterest",
        "com.ubercab.Uber": "uber",
        "com.google.Maps": "comgooglemaps",
        "com.google.Gmail": "googlegmail",
        "com.google.chrome.ios": "googlechrome",
        "com.microsoft.office.outlook": "ms-outlook",
        "us.zoom.videomeetings": "zoomus",
        "com.microsoft.skydrive": "ms-excel",
        "com.skype.skype": "skype",
        "com.tencent.xin": "weixin",
        "com.tencent.WeChat": "weixin",
        "com.ss.iphone.ugc.Aweme": "snssdk1233",
        "com.linkedin.LinkedIn": "linkedin",
        "com.soundcloud.TouchApp": "soundcloud",
        "com.shazam": "shazam",
        "com.waze": "waze",
    ]

    // Remembers an app this tool installed, so OPEN keeps working even when
    // the platform's LaunchServices query can't see inside other sandboxes.
    // The record lives in InstallLedger, whose published set flips every
    // observing pill to OPEN the moment an install starts. MainActor because
    // the ledger publishes to SwiftUI; every caller (InstallServer, the
    // product page) already runs on the main actor.
    @MainActor
    static func recordInstall(_ bundleID: String) {
        InstallLedger.shared.record(bundleID)
    }

    static func isInstalled(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }
        if launchServicesAnswer(bundleID) == true { return true }
        if workspaceAnswer(bundleID) == true { return true }
        if let scheme = schemeCandidate(for: bundleID), UIApplication.shared.canOpenURL(scheme) { return true }
        // The record can only speak when no system probe is available to
        // contradict it — otherwise an app deleted from the Home Screen would
        // keep promising OPEN forever.
        if !systemProbeAvailable { return record().contains(bundleID) }
        return false
    }

    // The install-state probe WITHOUT the "installed by this tool" record —
    // the system's own answer. Used to catch uninstalls: after the user
    // deletes an app from the Home Screen the record still lists it, but
    // LaunchServices (and the workspace list, and the scheme probe) no longer
    // do.
    //   true   → the system sees the app; the record can be trusted.
    //   false  → the system positively says it's gone; the record is stale.
    //   nil    → no probe could answer (LaunchServices refused, no workspace
    //            query works, no known URL scheme); the record is kept rather
    //            than guessed at.
    // MainActor because the scheme probe touches UIApplication.
    @MainActor
    static func verifyInstalled(_ bundleID: String) -> Bool? {
        guard !bundleID.isEmpty else { return false }
        if let answer = launchServicesAnswer(bundleID) { return answer }
        if let answer = workspaceAnswer(bundleID) { return answer }
        if let scheme = schemeCandidate(for: bundleID) {
            return UIApplication.shared.canOpenURL(scheme)
        }
        return nil
    }

    // Whether any system-level probe exists on this host at all.
    private static var systemProbeAvailable: Bool {
        Self.copyApplicationURLs != nil || WorkspaceBridge.shared.instance != nil
    }

    // Tries to bring the installed app to the front, like the App Store's OPEN.
    // MainActor because it touches UIApplication and the console log.
    @MainActor
    @discardableResult
    static func openApp(_ bundleID: String) -> Bool {
        var candidates: [URL] = []
        if let scheme = schemeCandidate(for: bundleID) { candidates.append(scheme) }
        if let plain = URL(string: "\(bundleID.lowercased())://") { candidates.append(plain) }
        for candidate in candidates {
            if UIApplication.shared.canOpenURL(candidate) {
                UIApplication.shared.open(candidate)
                return true
            }
        }
        ConsoleLog.shared.add(.warn, "Couldn't open \(bundleID): iOS only opens apps through their own URL scheme")
        return false
    }

    private static func schemeCandidate(for bundleID: String) -> URL? {
        if let known = schemes[bundleID] { return URL(string: "\(known)://") }
        let lowered = bundleID.lowercased()
        for (identifier, scheme) in schemes where identifier.lowercased() == lowered {
            return URL(string: "\(scheme)://")
        }
        return nil
    }

    // The LaunchServices answer: true / false only when the system really
    // answered. `nil` when the symbol is missing, the call fails, or LS throws
    // — those mean "unknown", NOT "not installed", so a locked-down host can
    // never wipe the install record (and flip OPEN pills to GET) by accident.
    private static func launchServicesAnswer(_ bundleID: String) -> Bool? {
        guard let function = Self.copyApplicationURLs else { return nil }
        var answer: Bool?
        _ = ObjCRuntimeGuard.catchException {
            var error: CFError?
            guard let unmanaged = function(bundleID as CFString, &error) else { return }
            let array = unmanaged.takeRetainedValue() as NSArray
            answer = array.count > 0
        }
        return answer
    }

    // MARK: LSApplicationWorkspace fallback

    // The private workspace API answers for every app registered with
    // LaunchServices, including itms-services installs. Which selectors exist
    // changes between OS builds — the 0.9/1.0 launch crash was exactly this:
    // `installedApps` was gone, the blind `perform` raised an ObjC exception,
    // and the app aborted on the first render. WorkspaceBridge snapshots what
    // THIS system actually offers, once, behind the exception guard.
    private final class WorkspaceBridge {
        let instance: NSObject?
        // Bulk-list getters in preference order (only ones that responded).
        let listSelectors: [Selector]
        // applicationForBundleIdentifier: when that responds — the fallback
        // probe on systems where the bulk list is gone.
        let perAppSelector: Selector?
        // Bundle-ID getters on LSApplicationProxy, in preference order.
        let identifierSelectors: [Selector]

        private let lock = NSLock()
        // nil bundleIDs inside the cache means "the probe threw" — an unknown,
        // NOT an answered-empty list. Caching the distinction keeps a throwing
        // probe from ever looking like "nothing is installed".
        private var listCache: (bundleIDs: Set<String>?, stamp: Date)?
        private var perAppCache: [String: (answer: Bool, stamp: Date)] = [:]
        private let cacheLifetime: TimeInterval = 3

        static let shared: WorkspaceBridge = {
            let absent = WorkspaceBridge(instance: nil, list: [], perApp: nil, identifiers: [])
            // NSObject.Type cast: NSClassFromString hands back AnyClass, which
            // exposes neither responds(to:) nor perform(_:) in Swift.
            guard let cls = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type else { return absent }

            var workspace: NSObject?
            _ = ObjCRuntimeGuard.catchException {
                let creator = NSSelectorFromString("defaultWorkspace")
                // responds(to:) on the CLASS checks class methods; performing
                // an unresponsive class method would throw the same
                // NSInvalidArgumentException the old code died from.
                guard cls.responds(to: creator) else { return }
                workspace = cls.perform(creator)?.takeUnretainedValue() as? NSObject
            }
            guard let workspace else { return absent }

            let listNames = ["installedApps", "allInstalledApplications", "installedUserApplications"]
            let listSelectors = listNames
                .map(NSSelectorFromString)
                .filter { workspace.responds(to: $0) }

            let perApp = NSSelectorFromString("applicationForBundleIdentifier:")
            let perAppSelector: Selector? = workspace.responds(to: perApp) ? perApp : nil

            // Proxy identifier getters are instance methods on the returned
            // LSApplicationProxy objects; each proxy is checked with
            // responds(to:) at enumeration time, so no static filter here.
            let identifierSelectors = ["applicationIdentifier", "bundleIdentifier"]
                .map(NSSelectorFromString)

            return WorkspaceBridge(
                instance: workspace,
                list: listSelectors,
                perApp: perAppSelector,
                identifiers: identifierSelectors
            )
        }()

        init(instance: NSObject?, list: [Selector], perApp: Selector?, identifiers: [Selector]) {
            self.instance = instance
            self.listSelectors = list
            self.perAppSelector = perApp
            self.identifierSelectors = identifiers
        }

        // The full installed list. Returns nil when this system offers no bulk
        // selector or the call failed (unknown); an empty Set IS an answer.
        func bulkList() -> Set<String>? {
            guard let workspace = instance, !listSelectors.isEmpty else { return nil }

            let now = Date()
            lock.lock()
            if let cache = listCache, now.timeIntervalSince(cache.stamp) < cacheLifetime {
                lock.unlock()
                return cache.bundleIDs
            }
            lock.unlock()
            // NOTE: a cached nil is "the probe failed" — unknown, never an
            // answered-empty list.

            var bundleIDs: Set<String>?
            _ = ObjCRuntimeGuard.catchException {
                for listSelector in listSelectors {
                    guard let proxies = workspace.perform(listSelector)?.takeUnretainedValue() as? [NSObject] else {
                        continue
                    }
                    var found = Set<String>()
                    for proxy in proxies {
                        for idSelector in identifierSelectors {
                            guard proxy.responds(to: idSelector) else { continue }
                            if let identifier = proxy.perform(idSelector)?.takeUnretainedValue() as? String,
                               !identifier.isEmpty {
                                found.insert(identifier)
                                break
                            }
                        }
                    }
                    bundleIDs = found
                    break
                }
            }

            // Cache BOTH outcomes for the burst window: an answered list (its
            // contents) and a failure (nil) so a throwing probe isn't hammered
            // once per rendered row. The next attempt happens after the
            // cache lifetime expires.
            lock.lock()
            listCache = (bundleIDs, now)
            lock.unlock()

            return bundleIDs
        }

        // The per-app query for systems without the bulk list. Returns nil
        // when the selector doesn't exist or the call failed.
        func perAppInstalled(_ bundleID: String) -> Bool? {
            guard let workspace = instance, let perApp = perAppSelector else { return nil }

            let now = Date()
            lock.lock()
            if let cached = perAppCache[bundleID], now.timeIntervalSince(cached.stamp) < cacheLifetime {
                lock.unlock()
                return cached.answer
            }
            lock.unlock()

            var present = false
            let error = ObjCRuntimeGuard.catchException {
                // Non-nil LSApplicationProxy = registered and installed; nil =
                // the system answered "not installed".
                present = workspace.perform(perApp, with: bundleID)?.takeUnretainedValue() != nil
            }

            let answer: Bool? = error == nil ? present : nil
            if let answer {
                lock.lock()
                perAppCache[bundleID] = (answer, now)
                lock.unlock()
            }
            return answer
        }
    }

    // The workspace answer: true / false only when a probe really answered.
    // The bulk list wins when it exists (one call, cached); otherwise the
    // per-app query answers for this bundle ID alone.
    private static func workspaceAnswer(_ bundleID: String) -> Bool? {
        let bridge = WorkspaceBridge.shared
        guard bridge.instance != nil else { return nil }
        if let list = bridge.bulkList() {
            return list.contains(bundleID)
        }
        return bridge.perAppInstalled(bundleID)
    }

    // LSCopyApplicationURLsForBundleIdentifier(CFStringRef, CFErrorRef*) ->
    // CFArrayRef, resolved at runtime so older hosts or odd SDKs don't break
    // the build.
    private static let copyApplicationURLs: (@convention(c) (CFString, UnsafeMutablePointer<CFError?>?) -> Unmanaged<CFArray>?)? = {
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "LSCopyApplicationURLsForBundleIdentifier") {
            return unsafeBitCast(symbol, to: (@convention(c) (CFString, UnsafeMutablePointer<CFError?>?) -> Unmanaged<CFArray>?).self)
        }
        let framework = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY)
        guard let symbol = dlsym(framework, "LSCopyApplicationURLsForBundleIdentifier") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CFString, UnsafeMutablePointer<CFError?>?) -> Unmanaged<CFArray>?).self)
    }()

    // The persisted record of bundles this tool installed. The ledger owns
    // the live copy; this reads the same UserDefaults key directly so the
    // probe layer never has to reach into MainActor-published state.
    private static func record() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: recordKey) ?? [])
    }
}
