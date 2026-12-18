import SwiftUI

struct ReadableWidth: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    var background: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if sizeClass == .regular {
            content
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .background(background.ignoresSafeArea())
        } else {
            content
        }
    }
}

extension View {
    func readableWidth(background: Color = Color(.systemGroupedBackground)) -> some View {
        modifier(ReadableWidth(background: background))
    }
}

struct AppIcon: View {
    var url: URL?
    var size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color(.secondarySystemFill)
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(.separator), lineWidth: 0.5))
    }
}

struct AppRow: View {
    var app: AppSummary

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: app.artworkURL, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title)
                    .lineLimit(1)
                Text(app.developer.isEmpty ? app.bundleId : app.developer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

// The App Store's pill button: a blue capsule reading GET, a price or
// INSTALL, or the grey OPEN-style capsule for apps already owned.
struct StorePillButton: View {
    var title: String
    var systemImage: String?
    var filled: Bool
    var action: () -> Void

    init(title: String, systemImage: String? = nil, filled: Bool = true, action: @escaping () -> Void = {}) {
        self.title = title
        self.systemImage = systemImage
        self.filled = filled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.footnote.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(filled ? Color.white : Color.blue)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .frame(minWidth: 66)
            .background(Capsule().fill(filled ? Color.blue : Color(.systemGray5)))
            .opacity(filled ? 1 : 0.9)
        }
        .buttonStyle(.plain)
    }
}

// The small grey capsule with a spinner shown while the licence is acquired.
struct StorePillProgress: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.small)
                .tint(.blue)
            Text("GET")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .frame(minWidth: 66)
        .background(Capsule().fill(Color(.systemGray5)))
    }
}

// The App Store's circular download button: an outlined arrow, a progress
// ring with a stop square while downloading, a checkmark when done.
struct CircleDownloadButton: View {
    enum State { case idle, done }

    var state: State
    var action: () -> Void

    init(state: State, action: @escaping () -> Void = {}) {
        self.state = state
        self.action = action
    }

    var body: some View {
        switch state {
        case .idle:
            Button(action: action) {
                Circle()
                    .stroke(Color.blue.opacity(0.35), lineWidth: 1.5)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: "arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.blue)
                    )
            }
            .buttonStyle(.plain)
        case .done:
            Button(action: action) {
                Circle()
                    .fill(Color.blue)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    )
            }
            .buttonStyle(.plain)
        }
    }
}

// The ring shown in place of the arrow while a version downloads: progress on
// the circle, a stop square to cancel, and the percentage beside it. It
// observes the progress store directly, so only this little view re-renders
// while bytes flow and the rest of the list stays still.
struct ActiveDownloadRing: View {
    var action: () -> Void
    @ObservedObject private var store = DownloadProgressStore.shared

    init(action: @escaping () -> Void = {}) {
        self.action = action
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: action) {
                ZStack {
                    Circle().stroke(Color.blue.opacity(0.2), lineWidth: 2)
                    if let fraction = store.download.fraction {
                        Circle()
                            .trim(to: fraction)
                            .stroke(Color.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.blue)
                        .frame(width: 8, height: 8)
                }
                .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)

            if let fraction = store.download.fraction {
                Text("\(Int((fraction * 100).rounded(.down)))%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.blue)
                    .contentTransition(.numericText())
            }
        }
        .animation(.easeOut(duration: 0.25), value: store.download.fraction)
    }
}

// The App Store search field: grey rounded box with a magnifier.
struct SearchField: View {
    @Binding var text: String
    var placeholder: String
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.systemGray5)))
    }
}
