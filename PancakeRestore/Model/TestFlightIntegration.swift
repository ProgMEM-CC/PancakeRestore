import Foundation
import UIKit

// MARK: - Adapters bridging PancakeRestore into TestFlightKit
//
// TestFlightKit is written against protocols only; these three types are the
// whole glue between the app and the module.

// Bridges the app's existing Apple ID / GSA session (held inside the Go
// download core) into the kit.
//
// TODO: Verify via proxy capture — the download core doesn't expose its GSA
// session or Anisette headers to Swift yet. Once a header-bridge method lands
// in the core (for example a "sessionHeaders" call), this adapter starts
// answering for real; until then it reports exactly what is missing.
struct PancakeAuthProvider: AppleAuthSessionProviding {
    func sessionHeaders() async throws -> [String: String] {
        if let headers = try? await StoreCore.shared.call("sessionHeaders", as: [String: String].self),
           !headers.isEmpty {
            return headers
        }
        throw TestFlightError.needsLiveCapture(
            "the download core doesn't hand out its GSA session headers (X-Apple-ID-Session-Id, X-Apple-GS-Token) yet")
    }

    func anisetteHeaders() async throws -> [String: String] {
        if let headers = try? await StoreCore.shared.call("anisetteHeaders", as: [String: String].self),
           !headers.isEmpty {
            return headers
        }
        throw TestFlightError.needsLiveCapture(
            "the download core doesn't generate Anisette device headers (X-Apple-I-MD, X-Apple-I-MD-M) yet")
    }
}

// Bridges the device identity. iOS hides the UDID from public API, so on
// stock iOS the adapter submits a stable per-install identifier and says so;
// hosts running on jailbroken devices can return the real UDID instead.
struct PancakeDeviceIdentity: DeviceIdentityProviding {
    static let udidKey = "testFlightAlternateUDID"

    var udid: String {
        get async {
            let defaults = UserDefaults.standard
            if let known = defaults.string(forKey: Self.udidKey) { return known }
            let fresh = UUID().uuidString.uppercased()
            defaults.set(fresh, forKey: Self.udidKey)
            return fresh
        }
    }

    var hardwareModel: String {
        get async {
            var systemInfo = utsname()
            uname(&systemInfo)
            // `machine` is a 256-char C tuple; read it as a C string.
            var machine = ""
            withUnsafeBytes(of: &systemInfo.machine) { raw in
                if let base = raw.bindMemory(to: CChar.self).baseAddress {
                    machine = String(cString: base)
                }
            }
            return machine.isEmpty ? "iphone" : machine.lowercased()
        }
    }

    var productName: String {
        get async { await MainActor.run { UIDevice.current.model } }
    }

    var osVersion: String {
        get async { await MainActor.run { UIDevice.current.systemVersion } }
    }

    var deviceClass: String {
        get async {
            await MainActor.run {
                UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            }
        }
    }
}

// Bridges the app's local OTA install server (itms-services hand-off).
struct PancakeOTAInstaller: OTAInstallHandling {
    func install(ipa: URL, bundleID: String, version: String, title: String) async throws {
        // InstallServer is MainActor-isolated; the await hops to the main
        // actor for the hand-off.
        try await InstallServer.shared.install(ipa: ipa, bundleID: bundleID, version: version, title: title)
    }
}

// The client the app uses, with the adapters above wired in.
extension TestFlightClient {
    static var appClient: TestFlightClient {
        TestFlightClient(
            auth: PancakeAuthProvider(),
            device: PancakeDeviceIdentity(),
            installer: PancakeOTAInstaller(),
            logger: BlockTestFlightLogger(
                onLog: { message in Task { @MainActor in ConsoleLog.shared.add(message) } },
                onError: { message in Task { @MainActor in ConsoleLog.shared.add(.error, message) } }))
    }
}
