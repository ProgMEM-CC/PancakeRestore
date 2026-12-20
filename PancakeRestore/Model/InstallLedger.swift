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

    func contains(_ bundleID: String) -> Bool {
        installedBundleIDs.contains(bundleID)
    }
}
