import Foundation
import Network
import UIKit

@MainActor
final class InstallServer: ObservableObject {
    static let shared = InstallServer()

    static let defaultManifestService = "https://api.palera.in/genPlist"

    @Published var manifestService = UserDefaults.standard.string(forKey: "manifestService") ?? InstallServer.defaultManifestService {
        didSet { UserDefaults.standard.set(manifestService, forKey: "manifestService") }
    }

    @Published private(set) var serving: URL?
    @Published private(set) var bytesSent: Int64 = 0
    private var listener: NWListener?
    private var background: UIBackgroundTaskIdentifier = .invalid

    func install(ipa: URL, bundleID: String, version: String, title: String) throws {
        stop()

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.handle(connection, file: ipa) }
        }

        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.start(queue: .global(qos: .userInitiated))
        _ = ready.wait(timeout: .now() + 3)

        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw CoreError(kind: "install", message: "Could not start the local install server.")
        }

        self.listener = listener
        serving = ipa
        bytesSent = 0

        background = UIApplication.shared.beginBackgroundTask(withName: "PancakeRestore install") { [weak self] in
            Task { @MainActor in self?.stop() }
        }

        var manifest = URLComponents(string: manifestService)
        manifest?.queryItems = [
            URLQueryItem(name: "bundleid", value: bundleID),
            URLQueryItem(name: "name", value: title),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "fetchurl", value: "http://127.0.0.1:\(port)/app.ipa"),
        ]
        guard let manifestURL = manifest?.url?.absoluteString,
              let encoded = manifestURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let link = URL(string: "itms-services://?action=download-manifest&url=\(encoded)") else {
            stop()
            throw CoreError(kind: "install", message: "The manifest service address is not a valid URL.")
        }

        ConsoleLog.shared.add("Install: serving \(ipa.lastPathComponent) on 127.0.0.1:\(port)")
        ConsoleLog.shared.add("Install: asking iOS to install \(bundleID) \(version) (manifest from \(manifest?.host ?? "?"))")
        // Remember what this tool installed so the product page can show the
        // App Store's OPEN pill for it later.
        InstalledApps.recordInstall(bundleID)
        UIApplication.shared.open(link) { opened in
            if !opened {
                ConsoleLog.shared.add(.error, "Install: iOS refused to open the itms-services link")
            }
        }
    }

    func stop() {
        if serving != nil {
            ConsoleLog.shared.add("Install: server stopped after sending \(ByteCountFormatter.string(fromByteCount: bytesSent, countStyle: .file))")
        }
        listener?.cancel()
        listener = nil
        serving = nil
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    private func handle(_ connection: NWConnection, file: URL) {
        ConsoleLog.shared.add("Install: iOS installer connected")
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let line = request.split(separator: "\r\n").first.map(String.init) ?? ""
            let parts = line.split(separator: " ")
            guard parts.count >= 2, parts[1] == "/app.ipa", parts[0] == "GET" || parts[0] == "HEAD" else {
                Self.send(connection, status: "404 Not Found", headers: ["Content-Length": "0"], then: { connection.cancel() })
                return
            }

            guard let handle = try? FileHandle(forReadingFrom: file),
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                Self.send(connection, status: "500 Internal Server Error", headers: ["Content-Length": "0"], then: { connection.cancel() })
                return
            }

            let headers = [
                "Content-Type": "application/octet-stream",
                "Content-Length": String(size),
                "Connection": "close",
            ]
            Self.send(connection, status: "200 OK", headers: headers) {
                if parts[0] == "HEAD" {
                    connection.cancel()
                } else {
                    Self.stream(handle, to: connection) { sent in
                        // Copy the weak binding to an immutable local: capturing
                        // the weak var itself in the Task is a Swift 6 error.
                        let server = self
                        Task { @MainActor in server?.bytesSent += sent }
                    }
                }
            }
        }
    }

    nonisolated private static func send(_ connection: NWConnection, status: String, headers: [String: String], then: @escaping @Sendable () -> Void) {
        var head = "HTTP/1.1 \(status)\r\n"
        for (key, value) in headers { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in then() })
    }

    nonisolated private static func stream(_ handle: FileHandle, to connection: NWConnection, sent: @escaping @Sendable (Int64) -> Void) {
        let chunk = (try? handle.read(upToCount: 1 << 20)) ?? nil
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            Task { @MainActor in ConsoleLog.shared.add("Install: finished sending the IPA; iOS is installing it") }
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { error in
            if let error {
                try? handle.close()
                connection.cancel()
                Task { @MainActor in ConsoleLog.shared.add(.error, "Install: connection closed early: \(error)") }
                return
            }
            sent(Int64(chunk.count))
            stream(handle, to: connection, sent: sent)
        })
    }
}
