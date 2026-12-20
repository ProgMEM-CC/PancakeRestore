# TestFlightKit

A self-contained Swift module for an unofficial TestFlight client. It plugs
into any host app's existing Apple ID / GSA session and local `itms-services://`
OTA installer through clean protocols — it never references host classes.

**Scope guardrails:** only currently *active* beta builds are handled, and the
`.ipa` is kept encrypted exactly as Apple's CDN serves it. No downgrading, no
DRM stripping, no repackaging.

## Integration protocols

| Protocol | What the host provides |
| --- | --- |
| `AppleAuthSessionProviding` | GSA session headers (`X-Apple-ID-Session-Id`, `X-Apple-GS-Token`) + fresh Anisette headers (`X-Apple-I-MD`, `X-Apple-I-MD-M`, …) per request |
| `DeviceIdentityProviding` | UDID (real or stable alternate), hardware model, product name, OS version, device class |
| `OTAInstallHandling` | The host's local OTA installer: `install(ipa:bundleID:version:title:)` |
| `TestFlightLogging` | Routes kit logs into the host's console |

## Usage example (end-to-end flow)

```swift
// 1. Thin adapters over the host's existing session / device / installer.
struct MyAuthProvider: AppleAuthSessionProviding {
    let coreSession: MyExistingSession   // whatever the host already has
    func sessionHeaders() async throws -> [String: String] {
        try await coreSession.gsaHeaders()          // X-Apple-ID-Session-Id, X-Apple-GS-Token
    }
    func anisetteHeaders() async throws -> [String: String] {
        try await coreSession.anisette()            // X-Apple-I-MD, X-Apple-I-MD-M, …
    }
}

struct MyDeviceIdentity: DeviceIdentityProviding {
    // iOS hides the UDID from public API; hosts decide what to submit:
    // the real UDID on jailbroken hosts, a stable per-install identifier elsewhere.
    var udid: String { get async { MyDeviceStore.shared.udid } }
    var hardwareModel: String { get async { await UIDevice.current.hardwareModelLowercased() } }
    var productName: String { get async { UIDevice.current.model } }
    var osVersion: String { get async { UIDevice.current.systemVersion } }
    var deviceClass: String { get async { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" } }
}

struct MyInstaller: OTAInstallHandling {
    let server: MyExistingInstallServer
    func install(ipa: URL, bundleID: String, version: String, title: String) async throws {
        try server.install(ipa: ipa, bundleID: bundleID, version: version, title: title)
    }
}

// 2. Build the client.
let client = TestFlightClient(
    auth: MyAuthProvider(coreSession: session),
    device: MyDeviceIdentity(),
    installer: MyInstaller(server: installServer),
    logger: BlockTestFlightLogger(
        onLog: { ConsoleLog.shared.add($0) },
        onError: { ConsoleLog.shared.add(.error, $0) }))

// 3. Redeem a public invite code (verified live, no auth needed).
let redemption = try await client.redeem(inviteCode: "abc123xyz")
let app = redemption.app

// 4. Register the device (checks Apple's 30-device tester cap first).
_ = try await client.registerCurrentDevice()

// 5. List enrolled betas and their active builds.
let betas = try await client.enrolledBetas()
guard let build = betas.first?.latestBuild, build.isActive else { return }

// 6. Fetch the build manifest and stream the encrypted .ipa to disk.
let manifest = try await client.buildManifest(for: build)
for try await event in client.downloadBuild(
        manifest: manifest, app: app, build: build,
        into: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
    switch event {
    case .progress(let progress):
        print(progress.phase, Int((progress.fraction ?? 0) * 100), "%")
    case .completed(let downloaded):
        // 7. Hand off: local export (the file is an ordinary .ipa)…
        let export = client.exportLocation(downloaded)
        // …or straight into the OTA installer.
        try await client.install(downloaded)
    }
}
```

## Proxy verification checklist

Before flipping `allowUnverifiedRequests = true`, capture the official
TestFlight app (device Wi-Fi proxy in Proxyman/Charles, SSL pinning bypass
where required) and reconcile:

### 1. Sign-in / session (GSA)
- [ ] Confirm which of `X-Apple-ID-Session-Id` / `X-Apple-GS-Token` the
      TestFlight backend actually requires, and whether they rotate per request.
- [ ] Capture the Anisette set the app sends: `X-Apple-I-MD`, `X-Apple-I-MD-M`,
      `X-Apple-I-MD-RINFO` (typically `17106176`), `X-Apple-I-Client-Time`
      (ISO-8601 UTC), `X-Apple-I-TimeZone`, `X-Apple-I-Locale`, `X-Apple-I-MD-Locale`.
- [ ] Note the `User-Agent` exactly as sent.

### 2. Device registration
- [ ] Host + path (`TestFlightConfig.authenticatedBase` + `/v3/devices` is the
      scaffold's guess — replace with the captured one).
- [ ] Verb and payload: JSON or form-encoded? key names for UDID / model / OS
      (`udid`, `model`, `osVersion`, …).
- [ ] The "device list is full" response: status code (409? 400?) and body so
      `deviceLimitReached` maps precisely; confirm the 30-device cap in the
      response's `limit` field if present.
- [ ] The device-list endpoint + response shape (`devices[]`, keys).

### 3. Enrolled betas
- [ ] List endpoint + paging (cursor/page params).
- [ ] Response shape: array key (`betas` / `apps` / `data`), app fields
      (`name`, `bundleId`, `icon`), build fields (`version`, `buildNumber`,
      `uploadDate`, `expirationDate`, `releaseNotes`, `minimumOsVersion`, `size`).
- [ ] Date format(s) so `parseDate` handles them all.

### 4. Build manifest + CDN download
- [ ] Manifest endpoint per build (the scaffold guesses
      `/v3/builds/{id}/manifest`).
- [ ] Manifest response: CDN URL key (`url` / `location`), `size`,
      profile/provisioning metadata fields, any extra headers the CDN needs
      (they belong in `TFBuildManifest.rawHeaders`).
- [ ] Whether the CDN URL is time-limited (re-request per download).
- [ ] Range/Resume behaviour of the CDN if partial downloads should resume.

### 5. Public invite redemption (verified live, 2026-12)
- [x] `GET https://testflight.apple.com/join/{code}` — verified with a real
      code (5ek6GU1E / "OpenChamber"): valid → HTTP 200, app name in the
      title ("Join the {App} beta - TestFlight - Apple"), icon in `og:image`,
      "Available on iOS" in `og:description`; invalid → HTTP 404.
- [x] `GET /v1|v2|v3/invites/{code}` — verified **dead**: the generic
      daiquiri 404, byte-identical to a bogus path. Redemption parses the
      join page instead (`TestFlightClient.parseJoinPage`).
- [x] Joining the beta with an Apple ID happens in the official app via
      `itms-testflight://testflight.apple.com/join/{code}`
      (`TestFlightEndpoint.joinDeepLink`), Safari page as fallback.
- [ ] With a proxy capture, confirm private (email-list) invites phrase the
      page title differently ("Join to beta test …") and widen
      `appName(fromTitle:)` if so.
