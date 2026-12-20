import Foundation
import UIKit
import Darwin

// Detects whether an app is installed on this device, so the product page can
// show the App Store's OPEN pill for installed apps, a cloud icon for apps the
// Apple ID owns but hasn't installed, and GET for everything else.
//
// iOS has no public "is this app installed" API, so three layers are tried:
//   1. LaunchServices: LSCopyApplicationURLsForBundleIdentifier answers for any
//      bundle ID on the device (dynamically linked, so it also works on hosts
//      where the symbol is missing).
//   2. Apps that were installed from PancakeRestore's own install server.
//   3. A scheme whitelist for the most popular apps via canOpenURL.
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
        if launchServicesInstalled(bundleID) { return true }
        if UserDefaults.standard.stringArray(forKey: recordKey)?.contains(bundleID) == true { return true }
        if let scheme = schemeCandidate(for: bundleID), UIApplication.shared.canOpenURL(scheme) { return true }
        return false
    }

    // The install-state probe WITHOUT the "installed by this tool" record —
    // the system's own answer. Used to catch uninstalls: after the user
    // deletes an app from the Home Screen the record still lists it, but
    // LaunchServices (and the scheme probe) no longer do.
    //   true   → the system sees the app; the record can be trusted.
    //   false  → the system positively says it's gone; the record is stale.
    //   nil    → no probe could answer (LaunchServices unavailable and no
    //            known URL scheme); the record is kept rather than guessed at.
    // MainActor because the scheme probe touches UIApplication.
    @MainActor
    static func verifyInstalled(_ bundleID: String) -> Bool? {
        guard !bundleID.isEmpty else { return false }
        if Self.copyApplicationURLs != nil {
            return launchServicesInstalled(bundleID)
        }
        if let scheme = schemeCandidate(for: bundleID) {
            return UIApplication.shared.canOpenURL(scheme)
        }
        return nil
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

    // The LaunchServices query: returns true only when the system really sees
    // the bundle ID. A missing symbol or a locked-down host just means false,
    // and the other layers answer instead.
    private static func launchServicesInstalled(_ bundleID: String) -> Bool {
        guard let function = Self.copyApplicationURLs else { return false }
        var error: CFError?
        guard let unmanaged = function(bundleID as CFString, &error) else { return false }
        let array = unmanaged.takeRetainedValue() as NSArray
        return array.count > 0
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
}
