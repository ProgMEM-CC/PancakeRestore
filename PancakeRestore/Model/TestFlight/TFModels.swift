import Foundation

// MARK: - TestFlight domain models
//
// These mirror, field for field, the JSON the Go core's TestFlight methods
// return (Core/ipacore/testflight.go), which implements Apple's real
// TestFlight wire protocol: session authenticate, public-link resolve/accept,
// the enrolled-beta catalog and the FairPlay download authorisation.

// The public-link preview: what an invite code points at, before joining.
struct TFInvitePreview: Decodable, Equatable {
    var code: String
    var status: String
    var appId: Int64
    var name: String
    var developer: String?
    var compatible: Bool
    var compatibilityMessage: String?
    var platforms: [TFPlatformCompatibility]?

    var isOpen: Bool { status.isEmpty || status == "OPEN" }
    var statusText: String {
        switch status {
        case "", "OPEN": "Accepting new testers"
        case "FULL": "Beta is full"
        case "DISABLED": "Not accepting testers"
        case "NO_BUILDS": "No builds available"
        case "WITHDRAWN", "MISSING_APP": "No longer available"
        case "INVALID": "Invalid invite"
        default: status
        }
    }
}

struct TFPlatformCompatibility: Decodable, Equatable {
    var compatible: Bool
    var message: String?
}

// One active build of an enrolled beta, exactly what the official app's rows show.
struct TFBuild: Codable, Equatable {
    var buildId: Int64
    var shortVersion: String
    var buildVersion: String
    var expiration: String?
    var releaseDate: String?
    var fileSize: Int64?
    var whatsNew: String?
    var compatible: Bool?

    // "2.4 (317)" — the way TestFlight writes a version.
    var displayVersion: String {
        if shortVersion.isEmpty { return buildVersion }
        if buildVersion.isEmpty { return shortVersion }
        return "\(shortVersion) (\(buildVersion))"
    }

    var expirationDate: Date? {
        guard let expiration, !expiration.isEmpty else { return nil }
        if let date = Self.isoFractional.date(from: expiration) { return date }
        return Self.isoPlain.date(from: expiration)
    }

    // A build installs until its expiration date passes.
    var isActive: Bool {
        guard let expirationDate else { return true }
        return expirationDate > Date()
    }

    var daysUntilExpiry: Int? {
        guard let expirationDate else { return nil }
        let seconds = expirationDate.timeIntervalSinceNow
        if seconds <= 0 { return 0 }
        return max(1, Int(ceil(seconds / 86_400)))
    }

    var sizeText: String? {
        guard let fileSize, fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoPlain = ISO8601DateFormatter()
}

// One enrolled beta, matching the official app's home list.
struct TFBetaApp: Codable, Identifiable, Equatable {
    var appId: Int64
    var name: String
    var bundleId: String?
    var developer: String?
    // testing | previouslyTested, like the official app's two sections.
    var status: String
    var build: TFBuild?

    var id: String { String(appId) }
    var isTesting: Bool { status == "testing" }
}

struct TFBetaList: Decodable {
    var apps: [TFBetaApp]
}

// A downloaded TestFlight build reuses the store download result shape, so
// the app's existing installer and Downloads list handle it unchanged.
typealias TFDownloadedPackage = DownloadedPackage
