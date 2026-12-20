import Foundation

// MARK: - Endpoint configuration
//
// Every TestFlight request URL lives here so proxy captures (Proxyman /
// Charles) only have to be reconciled in one place.
//
// VERIFIED live (2026-12, against https://testflight.apple.com/join/5ek6GU1E):
//   GET https://testflight.apple.com/join/{code}
//     • valid code   → HTTP 200, HTML page titled "Join the {App} beta -
//       TestFlight - Apple" with the app icon in og:image and "Available on
//       iOS" in og:description.
//     • invalid code → HTTP 404 with a "Not Found" HTML body.
//   GET https://testflight.apple.com/v3/invites/{code} (and /v1, /v2, /api…)
//     → the generic daiquiri 404, byte-identical to a bogus path: those JSON
//     routes do not exist. The join page is the only unauthenticated surface.
//
// TODO: Verify via proxy capture — the authenticated in-app traffic. Capture
// the official TestFlight app with a proxy, then fill in:
//   1. The authenticated base host below (tf-oec / tf-nc / xp — pick what
//      the app actually contacts for tester records).
//   2. The device-registration path + JSON payload keys.
//   3. The enrolled-beta list path and its response shape.
//   4. The build-manifest path that returns the CDN .ipa URL.
public enum TestFlightConfig: Sendable {
    // Public, unauthenticated invite service (verified live).
    public static let publicBase = "https://testflight.apple.com"

    // TODO: Verify via proxy capture — authenticated tester backend host.
    public static let authenticatedBase = "https://tf-oec.apple.com"

    // How long normal API calls wait before giving up.
    public static let requestTimeout: TimeInterval = 30

    // The CDN download streams can run for minutes; idle intervals are short
    // so a stalled transfer is noticed quickly.
    public static let downloadTimeout: TimeInterval = 60 * 60 * 4
}

// MARK: - Request builders
//
// Each builder returns a bare URLRequest; header injection (GSA session +
// Anisette) is layered on by TestFlightClient so captures can diff the
// headers independently of the paths.
public enum TestFlightEndpoint: Sendable {

    // MARK: Public invite redemption (verified)

    // GET /join/{code} — public, no authentication, verified live. A valid
    // code answers HTTP 200 with the interstitial HTML (app name in the
    // title, icon in og:image); an invalid one answers 404 with a "Not
    // Found" body. The code is percent-encoded so stray characters can't
    // break the URL; Apple answers 404 for anything that isn't a real code.
    public static func inviteRedemption(code: String) -> URLRequest {
        let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        var request = URLRequest(url: URL(string: "\(TestFlightConfig.publicBase)/join/\(encoded)")!)
        request.httpMethod = "GET"
        request.timeoutInterval = TestFlightConfig.requestTimeout
        // The join page is a website; asking as Safari on iOS keeps Apple's
        // bot filtering from answering differently than it would in the wild.
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
            forHTTPHeaderField: "User-Agent")
        return request
    }

    // The link the official TestFlight app handles for a public invite —
    // opening it joins the beta with the signed-in Apple ID, which is the
    // one step Apple only exposes through their own authenticated client.
    public static func joinDeepLink(code: String) -> URL {
        let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        return URL(string: "itms-testflight://testflight.apple.com/join/\(encoded)")!
    }

    // The same invite in Safari, the fallback when the official app isn't
    // installed on this device.
    public static func joinWebPage(code: String) -> URL {
        let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? code
        return URL(string: "\(TestFlightConfig.publicBase)/join/\(encoded)")!
    }

    // MARK: Authenticated tester flows (scaffolded — TODO: Verify via proxy capture)

    // Registers the device with the tester backend, consuming one of the 30
    // device slots. The real path and payload keys must come from a capture;
    // the shape below mirrors the convention Apple's tester records use.
    public static func registerDevice(_ device: TFDevice) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(TestFlightConfig.authenticatedBase)/v3/devices")!)
        // TODO: Verify via proxy capture — path, verb and payload keys
        // ("udid", "model", "osVersion" …) plus whether the device goes in a
        // JSON body or form data.
        request.httpMethod = "POST"
        request.timeoutInterval = TestFlightConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = try? JSONEncoder().encode(device) {
            request.httpBody = body
        }
        return request
    }

    // Lists the registered devices, to show slot usage (Apple's cap: 30).
    public static func deviceSlots() -> URLRequest {
        var request = URLRequest(url: URL(string: "\(TestFlightConfig.authenticatedBase)/v3/devices")!)
        // TODO: Verify via proxy capture — list path and response keys.
        request.httpMethod = "GET"
        request.timeoutInterval = TestFlightConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    // Lists the betas this Apple ID is enrolled in.
    public static func enrolledBetas() -> URLRequest {
        var request = URLRequest(url: URL(string: "\(TestFlightConfig.authenticatedBase)/v3/betas")!)
        // TODO: Verify via proxy capture — list path, paging, response keys.
        request.httpMethod = "GET"
        request.timeoutInterval = TestFlightConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    // Asks for the install manifest of an active build: the CDN .ipa URL,
    // its size, and the device-bound provisioning profile metadata.
    public static func buildManifest(buildID: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "\(TestFlightConfig.authenticatedBase)/v3/builds/\(buildID)/manifest")!)
        // TODO: Verify via proxy capture — manifest path and response shape
        // (likely "url" / "size" / "profileName" keys).
        request.httpMethod = "GET"
        request.timeoutInterval = TestFlightConfig.requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}
