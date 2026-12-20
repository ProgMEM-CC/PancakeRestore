import Foundation

// Typed errors for the whole kit. LocalizedError so host UIs can present
// them without mapping.
public enum TestFlightError: Error, LocalizedError, Sendable {
    // The invite code didn't exist, was mistyped, or was revoked.
    case inviteNotFound(String)
    // The invite is real but Apple says it has no more room / expired.
    case inviteExpired(String)
    // The Apple ID is already enrolled; redemption is informational only.
    case alreadyRedeemed(String)
    // The tester's 30-device list is full; a device must be removed first.
    case deviceLimitReached(limit: Int)
    // No GSA session was available to authenticate the request.
    case notAuthenticated
    // The session died mid-flow; the host should re-authenticate.
    case sessionExpired
    // Apple answered with something the kit couldn't parse.
    case unexpectedResponse(status: Int, body: String)
    // The endpoint is scaffolded but its real shape needs a proxy capture.
    case needsLiveCapture(String)
    // Manifest request failed or the CDN URL was missing.
    case manifestUnavailable(String)
    // The download stream failed mid-transfer.
    case downloadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .inviteNotFound(let code):
            "\"\(code)\" isn't a valid TestFlight invite code. Check it and try again."
        case .inviteExpired(let code):
            "The invite \"\(code)\" has expired or has no tester slots left."
        case .alreadyRedeemed:
            "This Apple ID has already joined that beta."
        case .deviceLimitReached(let limit):
            "Apple allows \(limit) registered devices per Apple ID. Remove a device from your tester account and try again."
        case .notAuthenticated:
            "Sign in with your Apple ID first."
        case .sessionExpired:
            "Apple ended the TestFlight session. Sign in again."
        case .unexpectedResponse(let status, _):
            "Apple's TestFlight service answered HTTP \(status) with something unexpected."
        case .needsLiveCapture(let detail):
            "This TestFlight step isn't live yet: \(detail)"
        case .manifestUnavailable(let detail):
            "Couldn't get the build's install address: \(detail)"
        case .downloadFailed(let detail):
            "The build download failed: \(detail)"
        }
    }
}
