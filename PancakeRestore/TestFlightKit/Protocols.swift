import Foundation

// MARK: - TestFlightKit integration protocols
//
// TestFlightKit is deliberately codebase-agnostic: it never references the
// host app's classes. Whatever Apple ID / GSA session, device identity and
// OTA installer a host already has are bridged in through these protocols,
// so the kit can be dropped into Asspp, PancakeRestore or any other client
// by writing thin adapters.

// Supplies the Grand Slam Authentication (GSA) session headers for a signed-in
// Apple ID plus the Anisette device headers Apple's servers expect alongside
// them. A host that already signs in with GSA (ipatool-style clients, SideStore
// forks, …) wraps its existing session in a one-method adapter.
//
// TODO: Verify via proxy capture — confirm the exact header names the TestFlight
// backend expects in 2026 and whether both a session token and a GSA token are
// required simultaneously.
public protocol AppleAuthSessionProviding: Sendable {
    // Headers identifying the GSA session, typically:
    //   X-Apple-ID-Session-Id  — the session created at sign-in
    //   X-Apple-GS-Token       — the grand-slam token bound to that session
    // Returned as a plain dictionary so any host session shape fits.
    func sessionHeaders() async throws -> [String: String]

    // One-time Anisette device headers, typically:
    //   X-Apple-I-MD           — one-time serialised device data (OTP)
    //   X-Apple-I-MD-M         — the machine identifier (mid)
    //   X-Apple-I-MD-RINFO     — routing info, usually "17106176"
    //   X-Apple-I-Client-Time  — ISO-8601 UTC timestamp of the request
    //   X-Apple-I-TimeZone     — IANA zone, e.g. "America/Los_Angeles"
    //   X-Apple-I-Locale       — e.g. "en_US"
    //   X-Apple-I-MD-Locale    — e.g. "en_US"
    // Regenerated per request by the provider; the client never caches them.
    func anisetteHeaders() async throws -> [String: String]
}

// Supplies the hardware identity used to register the device as a tester.
// iOS does not expose the UDID through public API, so the host decides what
// "UDID" means for it: the real UDID on jailbroken hosts, or a stable
// per-install identifier elsewhere (registration will then only succeed for
// flows that accept alternate identifiers — see the README checklist).
public protocol DeviceIdentityProviding: Sendable {
    // The device identifier submitted with registration. Sent verbatim.
    var udid: String { get async }
    // Lower-case hardware model, e.g. "iphone14,2".
    var hardwareModel: String { get async }
    // Human product name, e.g. "iPhone 13 Pro".
    var productName: String { get async }
    // OS version string, e.g. "17.5.1".
    var osVersion: String { get async }
    // "iphone" / "ipad", matching Apple's device-class vocabulary.
    var deviceClass: String { get async }
}

// Hands a downloaded, still-encrypted .ipa to the host's local OTA installer
// (itms-services://). The kit never installs anything itself.
public protocol OTAInstallHandling: Sendable {
    // Serves the IPA locally and asks iOS to install it, exactly like the
    // host's install flow. Throws when the manifest service or the itms
    // hand-off fails.
    func install(ipa: URL, bundleID: String, version: String, title: String) async throws
}

// Routes the kit's progress notes into the host's log/console surface.
public protocol TestFlightLogging: Sendable {
    func log(_ message: String)
    func logError(_ message: String)
}

// A logging sink that does nothing, useful as a default parameter.
public struct NoOpTestFlightLogger: TestFlightLogging {
    public init() {}
    public func log(_ message: String) {}
    public func logError(_ message: String) {}
}

// Block-based logger so the host can bridge into its own console in one line.
public struct BlockTestFlightLogger: TestFlightLogging {
    public let onLog: @Sendable (String) -> Void
    public let onError: @Sendable (String) -> Void

    public init(
        onLog: @escaping @Sendable (String) -> Void = { _ in },
        onError: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.onLog = onLog
        self.onError = onError
    }

    public func log(_ message: String) { onLog(message) }
    public func logError(_ message: String) { onError(message) }
}
