import SwiftUI

// Live progress for the Apple components (first sign-in) and app downloads,
// kept in a store of its own. The old app-wide @Published progress made every
// observing view re-render four times a second while a download ran, which is
// what made the interface stutter; now only the views showing progress listen.
@MainActor
final class DownloadProgressStore: ObservableObject {
    static let shared = DownloadProgressStore()

    @Published var download = CoreProgress(phase: "idle", done: 0, total: 0)
    @Published var downloadSpeed: Double = 0
    @Published var signIn = CoreProgress(phase: "idle", done: 0, total: 0)
    @Published var signInSpeed: Double = 0
}

struct ProgressCard: View {
    enum Kind { case download, signIn }

    var kind: Kind
    @ObservedObject private var store = DownloadProgressStore.shared

    init(kind: Kind) {
        self.kind = kind
    }

    var body: some View {
        let progress = kind == .download ? store.download : store.signIn
        let speed = kind == .download ? store.downloadSpeed : store.signInSpeed

        HStack(spacing: 14) {
            ProgressRing(progress: progress)
                .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(progress.label)
                    .font(.subheadline.weight(.medium))
                if let details = Self.details(progress: progress, speed: speed) {
                    Text(details)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .animation(.easeOut(duration: 0.25), value: progress.fraction)
    }

    private static func details(progress: CoreProgress, speed: Double) -> String? {
        guard progress.phase == "downloading" || progress.phase == "downloadingComponents" else { return nil }
        guard progress.total > 1 else { return "Waiting for Apple…" }

        let done = ByteCountFormatter.string(fromByteCount: progress.done, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: progress.total, countStyle: .file)
        let size = progress.isApproximate ? "\(done) of about \(total)" : "\(done) of \(total)"

        guard speed > 0 else { return size }
        let speedText = ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
        let remaining = Double(max(0, progress.total - progress.done)) / speed
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        let left = formatter.string(from: remaining) ?? ""
        return progress.isApproximate ? "\(size) · \(speedText) · about \(left) left" : "\(size) · \(speedText) · \(left) left"
    }
}

// The App Store's circular indicator: a ring with the percentage inside while
// something downloads, a spinner for phases without a known size.
struct ProgressRing: View {
    var progress: CoreProgress

    var body: some View {
        ZStack {
            Circle().stroke(Color.blue.opacity(0.15), lineWidth: 3)

            if let fraction = progress.fraction {
                Circle()
                    .trim(to: fraction)
                    .stroke(Color.blue, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(Int((fraction * 100).rounded(.down)))%")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.blue)
                    .contentTransition(.numericText())
            } else if progress.phase == "idle" || progress.phase == "preparing" {
                ProgressView().controlSize(.small)
            } else {
                Text("…")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.blue)
            }
        }
    }
}

@MainActor
final class ProgressPoller {
    private var task: Task<Void, Never>?

    func start(_ operation: StoreCore.Operation, update: @escaping @MainActor (CoreProgress, Double) -> Void) {
        stop()
        task = Task {
            var speed: Double = 0
            var lastBytes: Int64 = 0
            var lastTime = Date()
            var lastPhase = ""
            while !Task.isCancelled {
                let current = operation.progress
                let now = Date()
                if current.phase != lastPhase {
                    lastPhase = current.phase
                    lastBytes = current.done
                    lastTime = now
                    speed = 0
                }
                let elapsed = now.timeIntervalSince(lastTime)
                if elapsed >= 1 {
                    let sample = Double(max(0, current.done - lastBytes)) / elapsed
                    speed = speed == 0 ? sample : speed * 0.7 + sample * 0.3
                    lastBytes = current.done
                    lastTime = now
                }
                update(current, speed)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
