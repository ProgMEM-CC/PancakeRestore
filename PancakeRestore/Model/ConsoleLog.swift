import Foundation
import Observation

@MainActor
@Observable
final class ConsoleLog {
    static let shared = ConsoleLog()

    struct Entry: Identifiable, Equatable {
        enum Level: String { case info, warn, error }

        let id = UUID()
        let date: Date
        let level: Level
        let message: String
    }

    private(set) var entries: [Entry] = []

    @ObservationIgnored private var coreSequence: Int64 = 0
    @ObservationIgnored private var poller: Task<Void, Never>?
    private let capacity = 3000

    func start() {
        guard poller == nil else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                self?.pullCore()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func add(_ message: String) {
        add(.info, message)
    }

    func add(_ level: Entry.Level, _ message: String) {
        append(Entry(date: .now, level: level, message: message))
    }

    func clear() {
        entries.removeAll()
    }

    var text: String {
        let formatter = Self.timeFormatter
        return entries.map { entry in
            let tag = entry.level == .info ? "" : "[\(entry.level.rawValue.uppercased())] "
            return "\(formatter.string(from: entry.date))  \(tag)\(entry.message)"
        }.joined(separator: "\n")
    }

    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func pullCore() {
        let fresh = CoreLogs.since(coreSequence)
        guard let last = fresh.last else { return }
        coreSequence = last.seq
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in fresh {
            append(Entry(
                date: parser.date(from: line.time) ?? .now,
                level: Entry.Level(rawValue: line.level) ?? .info,
                message: line.message
            ))
        }
    }

    private func append(_ entry: Entry) {
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }
}
