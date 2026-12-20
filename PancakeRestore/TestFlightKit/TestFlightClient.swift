import Foundation

// MARK: - Download events
//
// The download stream reports progress ticks and then exactly one completion
// event carrying the finished .ipa.
public enum TFDownloadEvent: Sendable {
    case progress(TFDownloadProgress)
    case completed(TFDownloadedBuild)
}

// MARK: - TestFlightClient
//
// A URLSession-based client for Apple's TestFlight service, built to be
// driven by the host's existing Apple ID session and installer through the
// integration protocols. It:
//   • injects GSA session + Anisette headers on every authenticated call,
//   • redeems public invite codes (verified live),
//   • registers devices with the 30-slot tester cap checked up front,
//   • lists enrolled betas and active builds,
//   • fetches build manifests and streams the encrypted .ipa to disk with
//     progress, never modifying the bytes Apple serves.
//
// The public invite endpoints are implemented for real. The authenticated
// tester endpoints (device registration, beta list, manifests) are fully
// scaffolded — requests are built and responses parsed, but until their
// paths/keys are confirmed against a proxy capture the client refuses to
// send them and throws `needsLiveCapture` with instructions. Set
// `allowUnverifiedRequests = true` (or pass it to the initializer) to send
// them once captures are in.
public struct TestFlightClient: Sendable {

    // Flip to true after reconciling TestFlightEndpoints with a proxy
    // capture; the authenticated flows then hit the live service.
    public var allowUnverifiedRequests: Bool

    private let auth: AppleAuthSessionProviding?
    private let device: DeviceIdentityProviding?
    private let installer: OTAInstallHandling?
    private let logger: TestFlightLogging
    private let session: URLSession

    public init(
        auth: AppleAuthSessionProviding?,
        device: DeviceIdentityProviding?,
        installer: OTAInstallHandling?,
        logger: TestFlightLogging = NoOpTestFlightLogger(),
        session: URLSession = .shared,
        allowUnverifiedRequests: Bool = false
    ) {
        self.auth = auth
        self.device = device
        self.installer = installer
        self.logger = logger
        self.session = session
        self.allowUnverifiedRequests = allowUnverifiedRequests
    }

    // MARK: Header injection

    // Layers the host's GSA session headers and fresh Anisette headers onto
    // an endpoint request. Also normalises Accept/User-Agent so the calls
    // look like the official client's traffic.
    private func authenticated(_ base: URLRequest) async throws -> URLRequest {
        var request = base
        guard let auth else { throw TestFlightError.notAuthenticated }
        let sessionHeaders = try await auth.sessionHeaders()
        for (key, value) in sessionHeaders { request.setValue(value, forHTTPHeaderField: key) }
        let anisette = try await auth.anisetteHeaders()
        for (key, value) in anisette { request.setValue(value, forHTTPHeaderField: key) }
        if request.value(forHTTPHeaderField: "Accept") == nil {
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        return request
    }

    // MARK: Public invite redemption (verified live)

    // Redeems a public TestFlight invite code by fetching Apple's public
    // join page — verified live: a valid code answers HTTP 200 with the
    // app's name, icon and availability in the page's title and meta tags,
    // an invalid one answers 404. Full invite links
    // ("https://testflight.apple.com/join/AbC12dEf") are accepted too; the
    // code is the last path component.
    //
    // The actual *joining* (adding the beta to the Apple ID) is Apple's own
    // authenticated step: the host hands the code to the official TestFlight
    // app through the itms-testflight:// deep link (see
    // TestFlightEndpoint.joinDeepLink). This method proves the invite is
    // real and returns its beta app.
    public func redeem(inviteCode rawCode: String) async throws -> TFInviteRedemption {
        guard let code = Self.normalizedInviteCode(rawCode) else {
            throw TestFlightError.inviteNotFound(rawCode)
        }

        let request = TestFlightEndpoint.inviteRedemption(code: code)
        logger.log("TestFlight: redeeming invite \(code)")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        // An invalid (mistyped, revoked or exhausted) code answers 404.
        guard status == 200 else {
            if status == 404 {
                throw TestFlightError.inviteNotFound(code)
            }
            throw TestFlightError.unexpectedResponse(status: status, body: String(decoding: data.prefix(400), as: UTF8.self))
        }

        let html = String(decoding: data, as: UTF8.self)
        guard let parsed = Self.parseJoinPage(html, code: code) else {
            throw TestFlightError.unexpectedResponse(status: status, body: String(decoding: data.prefix(400), as: UTF8.self))
        }
        logger.log("TestFlight: invite \(code) is for \(parsed.app.name)")
        return parsed
    }

    // Pulls the bare invite code out of whatever the user pasted: a raw code,
    // a full testflight.apple.com/join/… link, or a link with trailing
    // punctuation. Returns nil for input that can't be a code.
    static func normalizedInviteCode(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: #"(?i)testflight\.apple\.com/join/([A-Za-z0-9]+)"#, options: .regularExpression) {
            text = String(text[range].split(separator: "/").last ?? "")
        } else if text.contains("/") || text.contains("?") || text.contains("#") {
            // Some other URL shape: try its last path segment anyway.
            let parts = text.split { $0 == "/" || $0 == "?" || $0 == "#" || $0 == "=" }
            guard let last = parts.last, !last.isEmpty else { return nil }
            text = String(last)
        }
        // Strip punctuation glued to the code ("5ek6GU1E." from a sentence).
        text = text.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard !text.isEmpty else { return nil }
        return text
    }

    // Parses the public join page's HTML. Everything useful sits in the
    // document head:
    //   <title>Join the OpenChamber beta - TestFlight - Apple</title>
    //   <meta property="og:title" content="Join the OpenChamber beta" />
    //   <meta property="og:image" content="https://is1-ssl.mzstatic.com/…" />
    //   <meta property="og:description" content="Available on iOS" />
    //   <link rel="apple-touch-icon" href="…" />
    // Every field degrades gracefully; only a missing app name fails the
    // parse (a 200 page without a name is an unexpected answer).
    // TODO: Verify via proxy capture — confirm the title/meta layout for
    // private (email-list) invites too, which may phrase the title
    // differently ("Join to beta test …").
    static func parseJoinPage(_ html: String, code: String) -> TFInviteRedemption? {
        let meta = Self.metaTags(in: html)
        func content(_ names: [String]) -> String? {
            for name in names {
                if let hit = meta.first(where: { ($0["property"] ?? $0["name"] ?? "").caseInsensitiveCompare(name) == .orderedSame }),
                   let value = hit["content"], !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        let rawTitle = content(["og:title", "twitter:title"])
            ?? Self.firstMatch(in: html, pattern: #"<title>(.*?)</title>"#)
        guard let rawTitle else { return nil }

        let name = Self.appName(fromTitle: rawTitle)
        guard let name, !name.isEmpty else { return nil }

        let icon = content(["og:image", "og:image:secure_url", "twitter:image"])
            ?? Self.firstMatch(in: html, pattern: #"<link[^>]+rel="apple-touch-icon"[^>]+href="([^"]+)""#)
        let description = content(["og:description", "twitter:description", "description"])

        let app = TFBetaApp(
            id: code,
            name: name,
            bundleId: "",
            developer: "",
            iconURL: icon.flatMap(URL.init(string:)),
            latestBuild: nil)

        var note = ""
        if let description, description.contains("iOS") || description.contains("iPadOS") {
            note = description
        }
        return TFInviteRedemption(app: app, inviteCode: code, alreadyRedeemed: false, availability: note)
    }

    // "Join the OpenChamber beta - TestFlight - Apple" → "OpenChamber".
    // Handles the page title and the og:title form, with and without the
    // site suffix.
    static func appName(fromTitle title: String) -> String? {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - TestFlight - Apple", " | TestFlight", " - TestFlight"] {
            if text.hasSuffix(suffix) { text = String(text.dropLast(suffix.count)) }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        let lowered = text.lowercased()
        for prefix in ["join the ", "join to beta test ", "beta test "] where lowered.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        for suffix in [" beta app", " beta"] where text.lowercased().hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
            break
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // All <meta …> tags as attribute dictionaries; attribute order and the
    // self-closing slash don't matter.
    private static func metaTags(in html: String) -> [[String: String]] {
        let tagPattern = #"<meta\b[^>]*>"#
        let attributePattern = #"([A-Za-z-]+)\s*=\s*"([^"]*)""#
        guard let tagRegex = try? NSRegularExpression(pattern: tagPattern),
              let attributeRegex = try? NSRegularExpression(pattern: attributePattern) else { return [] }
        let whole = NSRange(html.startIndex..<html.endIndex, in: html)
        var tags: [[String: String]] = []
        for match in tagRegex.matches(in: html, range: whole) {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let tagNS = NSRange(tag.startIndex..<tag.endIndex, in: tag)
            var attributes: [String: String] = [:]
            for attribute in attributeRegex.matches(in: tag, range: tagNS) {
                guard let keyRange = Range(attribute.range(at: 1), in: tag),
                      let valueRange = Range(attribute.range(at: 2), in: tag) else { continue }
                attributes[String(tag[keyRange])] = String(tag[valueRange])
            }
            tags.append(attributes)
        }
        return tags
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: whole),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    // Tolerant build parser shared by invites, beta lists and manifests.
    // TODO: Verify via proxy capture — key names for version/build/date fields.
    static func parseBuild(_ object: [String: Any]) -> TFBuild {
        let id = Self.firstString(in: object, keys: ["id", "buildId", "externalIdentifier"])
            ?? Self.firstString(in: object, keys: ["buildNumber", "build"])
            ?? UUID().uuidString
        let version = Self.firstString(in: object, keys: ["version", "versionString", "appVersion"]) ?? ""
        let buildNumber = Self.firstString(in: object, keys: ["buildNumber", "build", "buildVersion"]) ?? ""
        let uploaded = Self.firstString(in: object, keys: ["uploadDate", "uploadedDate", "createdDate"])
            .flatMap(Self.parseDate)
        let expiration = Self.firstString(in: object, keys: ["expirationDate", "expiresOn", "expiryDate"])
            .flatMap(Self.parseDate)
        let notes = Self.firstString(in: object, keys: ["releaseNotes", "whatsNew", "description"]) ?? ""
        let minimumOS = Self.firstString(in: object, keys: ["minimumOsVersion", "minimumOS", "minOs"]) ?? ""
        let size = (object["size"] as? NSNumber)?.int64Value
            ?? (object["fileSize"] as? NSNumber)?.int64Value
        return TFBuild(
            id: id, versionString: version, buildNumber: buildNumber,
            uploadedDate: uploaded, expirationDate: expiration,
            releaseNotes: notes, minimumOS: minimumOS, sizeBytes: size)
    }

    // MARK: Authenticated flows (scaffolded)

    // Registers the current device with the tester backend, checking the
    // 30-device cap first so a full list fails fast with a clear error.
    public func registerCurrentDevice() async throws -> TFDeviceSlots {
        try requireVerified("device registration needs the real path and payload keys from a proxy capture")
        guard let device else { throw TestFlightError.notAuthenticated }

        let slots = try await deviceSlots()
        if slots.isFull {
            logger.logError("TestFlight: device list is full (\(slots.usedCount)/\(slots.limit))")
            throw TestFlightError.deviceLimitReached(limit: slots.limit)
        }

        let record = TFDevice(
            udid: await device.udid,
            hardwareModel: await device.hardwareModel,
            productName: await device.productName,
            osVersion: await device.osVersion,
            deviceClass: await device.deviceClass)
        let request = try await authenticated(TestFlightEndpoint.registerDevice(record))
        logger.log("TestFlight: registering \(record.productName) (\(record.udid))")
        let data = try await send(request)
        return Self.parseSlots(data, fallback: slots)
    }

    // The tester's registered devices and how close they are to Apple's cap.
    public func deviceSlots() async throws -> TFDeviceSlots {
        try requireVerified("the device list endpoint needs its real path from a proxy capture")
        let request = try await authenticated(TestFlightEndpoint.deviceSlots())
        let data = try await send(request)
        return Self.parseSlots(data, fallback: TFDeviceSlots(devices: []))
    }

    // The betas this Apple ID is enrolled in, with their active builds.
    public func enrolledBetas() async throws -> [TFBetaApp] {
        try requireVerified("the enrolled-beta list needs its real path and response shape from a proxy capture")
        let request = try await authenticated(TestFlightEndpoint.enrolledBetas())
        let data = try await send(request)
        return Self.parseBetaList(data)
    }

    // The install manifest for an active build: CDN URL, size, profile name.
    public func buildManifest(for build: TFBuild) async throws -> TFBuildManifest {
        try requireVerified("the build manifest needs its real path and response shape from a proxy capture")
        guard build.isActive else {
            throw TestFlightError.manifestUnavailable("build \(build.buildNumber) has expired")
        }
        let request = try await authenticated(TestFlightEndpoint.buildManifest(buildID: build.id))
        let data = try await send(request)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let urlString = Self.firstString(in: object, keys: ["url", "ipaUrl", "downloadUrl", "location"]),
              let url = URL(string: urlString) else {
            throw TestFlightError.manifestUnavailable("no download URL in the manifest response")
        }
        return TFBuildManifest(
            buildID: build.id,
            ipaURL: url,
            profileName: Self.firstString(in: object, keys: ["profileName", "provisioningProfile"]),
            sizeBytes: (object["size"] as? NSNumber)?.int64Value ?? (object["fileSize"] as? NSNumber)?.int64Value,
            rawHeaders: object["headers"] as? [String: String] ?? [:])
    }

    // MARK: Download

    // Streams the build's encrypted .ipa from Apple's CDN into `directory`,
    // emitting progress and finishing with the downloaded file. The bytes
    // are written to disk exactly as served — no decryption, no repackaging.
    public func downloadBuild(
        manifest: TFBuildManifest,
        app: TFBetaApp,
        build: TFBuild,
        into directory: URL
    ) -> AsyncThrowingStream<TFDownloadEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let safeName = app.name.isEmpty ? app.bundleId : app.name
                    // The version label falls back to the build number, so a
                    // build without a marketing version still names a file
                    // ("App (317).ipa") instead of "App ().ipa".
                    let versionLabel = build.versionString.isEmpty
                        ? (build.buildNumber.isEmpty ? build.id : build.buildNumber)
                        : build.versionString
                    var target = directory.appending(path: "\(safeName) \(versionLabel).ipa")
                    var counter = 2
                    while FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
                        target = directory.appending(path: "\(safeName) \(versionLabel) \(counter).ipa")
                        counter += 1
                    }

                    var request = URLRequest(url: manifest.ipaURL)
                    request.timeoutInterval = TestFlightConfig.downloadTimeout
                    for (key, value) in manifest.rawHeaders {
                        request.setValue(value, forHTTPHeaderField: key)
                    }
                    logger.log("TestFlight: downloading \(safeName) \(build.displayVersion)")

                    let (bytes, response) = try await session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        throw TestFlightError.downloadFailed("Apple's CDN answered HTTP \(status)")
                    }
                    let total = (response as? HTTPURLResponse)?.expectedContentLength
                    let totalBytes: Int64? = (total != nil && total! > 0) ? Int64(total!) : manifest.sizeBytes

                    FileManager.default.createFile(atPath: target.path(percentEncoded: false), contents: nil)
                    let handle = try FileHandle(forWritingTo: target)
                    defer { try? handle.close() }

                    continuation.yield(.progress(TFDownloadProgress(
                        phase: "downloading", bytesDownloaded: 0, totalBytes: totalBytes)))

                    // URLSession.AsyncBytes yields one byte at a time, so the
                    // bytes accumulate into a 64 KiB buffer and flush to disk
                    // per block — chunked writes, no per-byte FileHandle cost.
                    // The bytes are written exactly as served: encrypted .ipa,
                    // untouched.
                    var downloaded: Int64 = 0
                    var writtenSinceSample: Int64 = 0
                    var sampleTime = ContinuousClock.now
                    var buffer = [UInt8]()
                    buffer.reserveCapacity(1 << 16)

                    func flush() throws {
                        guard !buffer.isEmpty else { return }
                        try handle.write(contentsOf: Data(buffer))
                        downloaded += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: true)
                    }

                    for try await byte in bytes {
                        try Task.checkCancellation()
                        buffer.append(byte)
                        if buffer.count >= buffer.capacity {
                            try flush()
                            let elapsed = ContinuousClock.now - sampleTime
                            if elapsed.components.seconds >= 1 {
                                let seconds = Double(elapsed.components.seconds)
                                let speed = seconds > 0 ? Double(downloaded - writtenSinceSample) / seconds : 0
                                writtenSinceSample = downloaded
                                sampleTime = ContinuousClock.now
                                continuation.yield(.progress(TFDownloadProgress(
                                    phase: "downloading", bytesDownloaded: downloaded,
                                    totalBytes: totalBytes, speedBPS: speed)))
                            }
                        }
                    }
                    try flush()

                    let finished = TFDownloadedBuild(
                        ipaURL: target,
                        bundleID: app.bundleId,
                        name: safeName,
                        versionString: build.versionString,
                        buildNumber: build.buildNumber,
                        byteCount: downloaded)
                    continuation.yield(.progress(TFDownloadProgress(
                        phase: "finishing", bytesDownloaded: downloaded, totalBytes: totalBytes)))
                    logger.log("TestFlight: downloaded \(safeName) (\(downloaded) bytes)")
                    continuation.yield(.completed(finished))
                    continuation.finish()
                } catch {
                    logger.logError("TestFlight: download failed: \(error.localizedDescription)")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: Hand-off

    // Gives the downloaded .ipa to the host's OTA installer (itms-services).
    public func install(_ build: TFDownloadedBuild) async throws {
        guard let installer else {
            throw TestFlightError.needsLiveCapture("no OTA installer was provided to the client")
        }
        logger.log("TestFlight: handing \(build.name) \(build.displayVersion) to the installer")
        try await installer.install(
            ipa: build.ipaURL,
            bundleID: build.bundleID,
            version: build.displayVersion,
            title: build.name)
    }

    // The downloaded .ipa is an ordinary file; the host can share or export
    // it anywhere. Nothing to strip, nothing to re-sign.
    public func exportLocation(_ build: TFDownloadedBuild) -> URL {
        build.ipaURL
    }

    // MARK: Plumbing

    // The unverified endpoints refuse to send until a capture validates them.
    private func requireVerified(_ detail: String) throws {
        guard allowUnverifiedRequests else {
            throw TestFlightError.needsLiveCapture(detail)
        }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            return data
        case 401, 403:
            throw TestFlightError.sessionExpired
        case 409:
            throw TestFlightError.deviceLimitReached(limit: TFDeviceSlots.appleLimit)
        default:
            throw TestFlightError.unexpectedResponse(status: status, body: String(decoding: data.prefix(400), as: UTF8.self))
        }
    }

    private static func parseSlots(_ data: Data, fallback: TFDeviceSlots) -> TFDeviceSlots {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return fallback
        }
        let limit = (object["limit"] as? NSNumber)?.intValue ?? TFDeviceSlots.appleLimit
        let rows = (object["devices"] as? [[String: Any]]) ?? (object["data"] as? [[String: Any]]) ?? []
        let devices = rows.map { row in
            TFDeviceSlot(
                udid: firstString(in: row, keys: ["udid", "udId", "deviceId", "id"]) ?? "",
                name: firstString(in: row, keys: ["name", "deviceName"]) ?? "",
                model: firstString(in: row, keys: ["model", "hardwareModel", "productModel"]) ?? "",
                addedDate: firstString(in: row, keys: ["addedDate", "createdDate"]).flatMap(parseDate),
                isCurrent: row["isCurrent"] as? Bool ?? false)
        }
        .filter { !$0.udid.isEmpty }
        return TFDeviceSlots(devices: devices, limit: limit)
    }

    private static func parseBetaList(_ data: Data) -> [TFBetaApp] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let rows = (object["betas"] as? [[String: Any]])
            ?? (object["apps"] as? [[String: Any]])
            ?? (object["data"] as? [[String: Any]])
            ?? []
        return rows.compactMap { row in
            let appObject = (row["app"] as? [String: Any]) ?? row
            let bundleId = firstString(in: appObject, keys: ["bundleId", "bundle_id"]) ?? ""
            let name = firstString(in: appObject, keys: ["name", "appName"]) ?? bundleId
            guard !name.isEmpty || !bundleId.isEmpty else { return nil }
            let buildObject = (row["build"] as? [String: Any])
                ?? (row["latestBuild"] as? [String: Any])
                ?? (appObject["build"] as? [String: Any])
            return TFBetaApp(
                id: firstString(in: appObject, keys: ["id", "appId"]) ?? bundleId,
                name: name,
                bundleId: bundleId,
                developer: firstString(in: appObject, keys: ["developer", "provider"]) ?? "",
                iconURL: firstString(in: appObject, keys: ["icon", "iconUrl"]).flatMap(URL.init(string:)),
                latestBuild: buildObject.map(parseBuild))
        }
    }

    private static func firstString(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
            if let value = object[key] as? NSNumber, key != "size", key != "fileSize" { return value.stringValue }
        }
        return nil
    }

    private static func parseDate(_ text: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
