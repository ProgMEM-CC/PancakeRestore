import Foundation

// MARK: - Domain models
//
// Value types only: everything is Codable + Sendable so results can cross
// actor boundaries and be persisted by the host. Fields the private backend
// has not confirmed live are decoded defensively (decodeIfPresent / raw
// passthrough) so an unexpected shape degrades into a clear error instead of
// a crash.

// The device handed to registration. Mirrors what Apple's tester record
// carries: UDID, hardware model, human name and OS version.
public struct TFDevice: Codable, Sendable, Equatable {
    public var udid: String
    public var hardwareModel: String
    public var productName: String
    public var osVersion: String
    public var deviceClass: String

    public init(udid: String, hardwareModel: String, productName: String, osVersion: String, deviceClass: String) {
        self.udid = udid
        self.hardwareModel = hardwareModel
        self.productName = productName
        self.osVersion = osVersion
        self.deviceClass = deviceClass
    }
}

// One slot in the tester's registered-device list. Apple caps testers at
// 30 registered devices per Apple ID; the client reports the count and the
// limit so the host UI can warn before hitting the wall.
public struct TFDeviceSlot: Codable, Sendable, Identifiable, Equatable {
    public var id: String { udid }
    public var udid: String
    public var name: String
    public var model: String
    public var addedDate: Date?
    public var isCurrent: Bool

    public init(udid: String, name: String, model: String, addedDate: Date? = nil, isCurrent: Bool = false) {
        self.udid = udid
        self.name = name
        self.model = model
        self.addedDate = addedDate
        self.isCurrent = isCurrent
    }
}

public struct TFDeviceSlots: Codable, Sendable, Equatable {
    // Apple's documented tester cap. Parsed from the response when present.
    public static let appleLimit = 30

    public var devices: [TFDeviceSlot]
    public var limit: Int

    public var usedCount: Int { devices.count }
    public var isFull: Bool { devices.count >= limit }

    public init(devices: [TFDeviceSlot], limit: Int = TFDeviceSlots.appleLimit) {
        self.devices = devices
        self.limit = limit
    }
}

// A beta app the tester is enrolled in (or has just redeemed an invite for).
public struct TFBetaApp: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var name: String
    public var bundleId: String
    public var developer: String
    public var iconURL: URL?
    public var latestBuild: TFBuild?

    public init(
        id: String, name: String, bundleId: String, developer: String,
        iconURL: URL?, latestBuild: TFBuild?
    ) {
        self.id = id
        self.name = name
        self.bundleId = bundleId
        self.developer = developer
        self.iconURL = iconURL
        self.latestBuild = latestBuild
    }
}

// An active build of a beta app. Only currently active builds are handled —
// expired ones are filtered client-side by `isActive`.
public struct TFBuild: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var versionString: String
    public var buildNumber: String
    public var uploadedDate: Date?
    public var expirationDate: Date?
    public var releaseNotes: String
    public var minimumOS: String
    public var sizeBytes: Int64?

    public init(
        id: String, versionString: String, buildNumber: String,
        uploadedDate: Date? = nil, expirationDate: Date? = nil,
        releaseNotes: String = "", minimumOS: String = "", sizeBytes: Int64? = nil
    ) {
        self.id = id
        self.versionString = versionString
        self.buildNumber = buildNumber
        self.uploadedDate = uploadedDate
        self.expirationDate = expirationDate
        self.releaseNotes = releaseNotes
        self.minimumOS = minimumOS
        self.sizeBytes = sizeBytes
    }

    // A build stays installable until its expiration date passes.
    public var isActive: Bool {
        guard let expirationDate else { return true }
        return expirationDate > Date()
    }

    // "2.4 (317)" — the version and build together, like TestFlight shows.
    public var displayVersion: String {
        buildNumber.isEmpty ? versionString : "\(versionString) (\(buildNumber))"
    }

    // Days until the build stops installing; nil when Apple sent no date.
    public var daysUntilExpiry: Int? {
        guard let expirationDate else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expirationDate).day ?? 0
        return max(0, days)
    }
}

// The answer to redeeming a public invite code: the beta app plus what the
// public join page reveals about it (the join page carries no build data —
// builds appear once the authenticated list is wired to a proxy capture).
public struct TFInviteRedemption: Codable, Sendable, Equatable {
    public var app: TFBetaApp
    public var inviteCode: String
    public var alreadyRedeemed: Bool
    // The page's availability line ("Available on iOS") when present.
    public var availability: String

    public init(app: TFBetaApp, inviteCode: String, alreadyRedeemed: Bool = false, availability: String = "") {
        self.app = app
        self.inviteCode = inviteCode
        self.alreadyRedeemed = alreadyRedeemed
        self.availability = availability
    }
}

// Where a build's encrypted .ipa can be pulled from, alongside its
// device-bound provisioning profile metadata. Apple serves TestFlight IPAs
// FairPlay-free but with an embedded mobileprovision bound to registered
// testers; the kit downloads both as served and never modifies them.
public struct TFBuildManifest: Codable, Sendable, Equatable {
    public var buildID: String
    public var ipaURL: URL
    public var profileName: String?
    public var sizeBytes: Int64?
    public var rawHeaders: [String: String]

    public init(
        buildID: String, ipaURL: URL, profileName: String? = nil,
        sizeBytes: Int64? = nil, rawHeaders: [String: String] = [:]
    ) {
        self.buildID = buildID
        self.ipaURL = ipaURL
        self.profileName = profileName
        self.sizeBytes = sizeBytes
        self.rawHeaders = rawHeaders
    }
}

// Progress reported while a build downloads. `phase` walks
// "connecting" → "downloading" → "finishing"; `fraction` is nil while the
// total size is unknown.
public struct TFDownloadProgress: Sendable, Equatable {
    public var phase: String
    public var bytesDownloaded: Int64
    public var totalBytes: Int64?
    public var speedBPS: Double

    public var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, Double(bytesDownloaded) / Double(totalBytes))
    }

    public init(phase: String, bytesDownloaded: Int64, totalBytes: Int64?, speedBPS: Double = 0) {
        self.phase = phase
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.speedBPS = speedBPS
    }
}

// The finished download: the encrypted .ipa on disk, ready for local export
// or the OTA installer hand-off.
public struct TFDownloadedBuild: Codable, Sendable, Equatable {
    public var ipaURL: URL
    public var bundleID: String
    public var name: String
    public var versionString: String
    public var buildNumber: String
    public var byteCount: Int64

    public init(
        ipaURL: URL, bundleID: String, name: String,
        versionString: String, buildNumber: String, byteCount: Int64
    ) {
        self.ipaURL = ipaURL
        self.bundleID = bundleID
        self.name = name
        self.versionString = versionString
        self.buildNumber = buildNumber
        self.byteCount = byteCount
    }

    public var displayVersion: String {
        buildNumber.isEmpty ? versionString : "\(versionString) (\(buildNumber))"
    }
}
