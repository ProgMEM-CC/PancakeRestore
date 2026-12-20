import Foundation
import Security

final class StoreCore: @unchecked Sendable {
    static let shared = StoreCore()

    private let queue = DispatchQueue(label: "pancakerestore.core", qos: .userInitiated, attributes: .concurrent)
    private var started = false
    private let lock = NSLock()

    static var stateDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "ipatool", directoryHint: .isDirectory)
    }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }

        try FileManager.default.createDirectory(at: Self.stateDirectory, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var directory = Self.stateDirectory
        try? directory.setResourceValues(excluded)

        // JSONSerialization keeps booleans and numbers real JSON types, which
        // the core's config struct expects for the downloader settings.
        let config: [String: Any] = [
            "stateDirectory": Self.stateDirectory.path(percentEncoded: false),
            "keychainKey": try KeychainKey.hex(),
            "homeDirectory": NSHomeDirectory(),
            "temporaryDirectory": NSTemporaryDirectory(),
            "parallelDownload": UserDefaults.standard.object(forKey: "parallelDownload") as? Bool ?? true,
            "splitParts": UserDefaults.standard.object(forKey: "downloadSplitParts") as? Int ?? 8,
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
        let reply = json.withCString { take(PRInit($0)) }
        _ = try decode(reply, as: Empty.self)
        started = true
    }

    func call<Result: Decodable>(
        _ method: String,
        _ arguments: any Encodable = Empty(),
        as type: Result.Type = Result.self,
        operation: Operation? = nil
    ) async throws -> Result {
        try start()
        let operation = operation ?? Operation()
        let body = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)

        let reply: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    let raw = method.withCString { methodPointer in
                        body.withCString { bodyPointer in
                            take(PRCall(operation.id, methodPointer, bodyPointer))
                        }
                    }
                    continuation.resume(returning: raw)
                }
            }
        } onCancel: {
            operation.cancel()
        }
        return try decode(reply, as: Result.self)
    }

    final class Operation: @unchecked Sendable {
        let id = PRNewOperation()

        func cancel() { PRCancel(id) }

        var progress: CoreProgress {
            let data = take(PRProgress(id))
            return (try? JSONDecoder().decode(CoreProgress.self, from: data)) ?? CoreProgress(phase: "idle", done: 0, total: 0)
        }
    }
}

struct Empty: Codable {}

struct CoreProgress: Decodable, Equatable {
    var phase: String
    var done: Int64
    var total: Int64

    var fraction: Double? {
        total > 1 ? min(1, Double(done) / Double(total)) : nil
    }

    var percentText: String? {
        fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
    }

    var isApproximate: Bool { phase == "downloadingComponents" }

    var label: String {
        switch phase {
        case "downloadingComponents": "Downloading Apple components…"
        case "signingIn": "Setting up and signing in…"
        case "preparing": "Preparing…"
        case "listingVersions": "Fetching versions…"
        case "acquiringLicense": "Getting a licence for this free app…"
        case "downloading": "Downloading…"
        case "finishing": "Writing licence into the IPA…"
        default: "Working…"
        }
    }
}

struct CoreError: LocalizedError, Decodable {
    var kind: String
    var message: String

    var errorDescription: String? {
        switch kind {
        case "notSignedIn": "You're not signed in."
        case "invalidCredentials": "Apple didn't accept that Apple ID or password."
        case "passwordTokenExpired": "Apple ended your session. Sign in again."
        case "keychainCorrupt": "The encrypted sign-in data on this device is damaged, so sign-in can't be saved. Remove the keychain file below, then sign in again."
        case "licenseRequired": "This Apple ID has never downloaded this app. Tap GET to get it with your Apple ID (free apps only), or get it once from the App Store. Paid apps are never bought."
        case "subscriptionRequired": "This app needs a subscription on this Apple ID."
        case "cancelled": "Cancelled."
        default: message.contains("returned HTTP 503")
            ? "Apple is limiting sign-in from this network right now. Wait a few minutes, or switch between Wi-Fi and mobile data, then try again."
            : message
        }
    }
}

private struct Reply<Result: Decodable>: Decodable {
    var ok: Bool
    var result: Result?
    var error: CoreError?
}

enum CoreLogs {
    struct Entry: Decodable {
        var seq: Int64
        var time: String
        var level: String
        var message: String
    }

    static func since(_ sequence: Int64) -> [Entry] {
        let data = take(PRLogs(sequence))
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
}

private func take(_ pointer: UnsafeMutablePointer<CChar>?) -> Data {
    guard let pointer else { return Data() }
    defer { PRFree(pointer) }
    return Data(bytes: pointer, count: strlen(pointer))
}

private func decode<Result: Decodable>(_ data: Data, as type: Result.Type) throws -> Result {
    let reply = try JSONDecoder().decode(Reply<Result>.self, from: data)
    guard reply.ok else {
        throw reply.error ?? CoreError(kind: "internal", message: "The core returned an error without details.")
    }
    if let result = reply.result { return result }
    if let empty = Empty() as? Result { return empty }
    throw CoreError(kind: "internal", message: "The core returned no result.")
}

enum KeychainKey {
    private static let service = "PancakeRestore.CoreKey"
    private static let fallbackFile = "core-key.bin"

    // The key that encrypts the core's sign-in data on disk must stay the
    // same across launches, or every launch produces a fresh key that can no
    // longer decrypt what the last one wrote — which looks like PancakeRestore
    // forgetting the sign-in on every reopen. The iOS Keychain is the primary
    // home, but it can be unavailable on some sideloaded installs (missing
    // entitlements, re-signed builds), so the key is mirrored into a file in
    // Application Support and either home is trusted on its own.
    static func hex() throws -> String {
        let keychainValue = read()

        if let keychainValue {
            writeFallbackFile(keychainValue)
            return keychainValue
        }

        if let fileValue = readFallbackFile() {
            saveToKeychain(fileValue)
            return fileValue
        }

        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CoreError(kind: "internal", message: "Could not create a random key.")
        }
        let value = bytes.map { String(format: "%02x", $0) }.joined()
        saveToKeychain(value)
        writeFallbackFile(value)
        return value
    }

    private static func saveToKeychain(_ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess && status != errSecDuplicateItem {
            ConsoleLog.shared.add(.warn, "Could not save the credential key to the Keychain (\(status)); keeping it in the app container instead")
        }
    }

    private static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func fallbackURL() -> URL {
        URL.applicationSupportDirectory.appending(path: fallbackFile, directoryHint: .notDirectory)
    }

    private static func readFallbackFile() -> String? {
        guard let data = try? Data(contentsOf: fallbackURL()) else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        // A 64-character lowercase-hex string only: anything else (including
        // a truncated file) is ignored rather than trusted.
        let isHex = { (character: Character) in
            (character >= "0" && character <= "9") || (character >= "a" && character <= "f")
        }
        guard value.count == 64, value.allSatisfy(isHex) else { return nil }
        return value
    }

    private static func writeFallbackFile(_ value: String) {
        let url = fallbackURL()
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try value.data(using: .utf8)?.write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        } catch {
            ConsoleLog.shared.add(.warn, "Could not mirror the credential key to the app container: \(error.localizedDescription)")
        }
    }
}
