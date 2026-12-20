import Foundation

// An observable record of the apps PancakeRestore has installed on this
// device. The product page, the action pills and the Downloads list observe
// it, so the moment an install starts every GET / INSTALL pill flips to
// OPEN without the user having to leave the page and come back.
//
// Persistence uses the same UserDefaults key the old InstalledApps record
// used, so installs recorded by earlier versions carry over.
@MainActor
final class InstallLedger: ObservableObject {
    static let shared = InstallLedger()

    private static let key = "installedByPancakeRestore"

    @Published private(set) var installedBundleIDs: Set<String>

    private init() {
        installedBundleIDs = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    // Records a bundle ID as installed by this tool. Safe to call repeatedly;
    // the set only publishes a change the first time.
    func record(_ bundleID: String) {
        guard !bundleID.isEmpty, !installedBundleIDs.contains(bundleID) else { return }
        installedBundleIDs.insert(bundleID)
        UserDefaults.standard.set(installedBundleIDs.sorted(), forKey: Self.key)
    }

    // Forgets an entry (offered alongside the IPA delete action so a removed
    // download doesn't keep promising OPEN).
    func forget(_ bundleID: String) {
        guard installedBundleIDs.contains(bundleID) else { return }
        installedBundleIDs.remove(bundleID)
        UserDefaults.standard.set(installedBundleIDs.sorted(), forKey: Self.key)
    }

    // Drops entries the system says are no longer installed. Runs when the
    // app comes back to the foreground: this is when the user could have
    // deleted an app from the Home Screen, and it's the moment every
    // observing OPEN pill flips to the App Store's cloud/GET state without
    // the user having to leave the page. Bundles the probe can't answer for
    // (no LaunchServices and no known URL scheme) are kept.
    func reconcile() {
        // Iterate a snapshot: forget() mutates the live set.
        let snapshot = installedBundleIDs
        for bundleID in snapshot {
            guard let installed = InstalledApps.verifyInstalled(bundleID), !installed else { continue }
            forget(bundleID)
            ConsoleLog.shared.add("\(bundleID) is no longer installed; showing the download button again")
        }
    }

    func contains(_ bundleID: String) -> Bool {
        installedBundleIDs.contains(bundleID)
    }
}
