import SwiftUI
import UIKit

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
    var showsPasteButton = false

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
            } else if showsPasteButton, UIPasteboard.general.hasStrings {
                Button {
                    text = UIPasteboard.general.string ?? ""
                    onSubmit()
                } label: {
                    Image(systemName: "doc.on.clipboard")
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

// The App Store's hairline divider, indented like the ones between product
// page sections.
struct AppStoreDivider: View {
    var inset: CGFloat = 16

    var body: some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(height: 0.5)
            .padding(.leading, inset)
    }
}

// A product page section title, the way the App Store writes them: a large
// bold heading with room to breathe.
struct StoreSectionTitle: View {
    var title: String
    var trailing: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.weight(.bold))
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// The ring that replaces the GET pill while the app itself downloads: progress
// around the circle and a stop square inside, exactly like the App Store's
// header button. Only this view listens to progress, so the page stays still.
struct HeaderDownloadRing: View {
    var action: () -> Void
    @ObservedObject private var store = DownloadProgressStore.shared

    init(action: @escaping () -> Void = {}) {
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.blue.opacity(0.2), lineWidth: 2.5)
                if let fraction = store.download.fraction {
                    Circle()
                        .trim(to: fraction)
                        .stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(Color.blue)
                    .frame(width: 11, height: 11)
            }
            .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.25), value: store.download.fraction)
    }
}

// The App Store's cloud button: shown for apps the Apple ID owns but that are
// not installed on this device.
struct CloudDownloadButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.blue)
                .frame(width: 44, height: 32)
        }
        .buttonStyle(.plain)
    }
}

// The Age | Size | Developer strip under the product header.
struct ProductInfoStrip: View {
    var entries: [(label: String, value: String)]
    var redacted: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(Color(.separator))
                        .frame(width: 0.5)
                        .frame(maxHeight: 30)
                }
                VStack(alignment: .center, spacing: 3) {
                    Text(entries[index].label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entries[index].value)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .redacted(reason: redacted ? .placeholder : [])
            }
        }
    }
}

// A label/value row for the Information section of the product page.
struct ProductInfoRow: View {
    var label: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

// The App Store's screenshot carousel: rounded phone screenshots in a
// horizontal strip.
struct ScreenshotCarousel: View {
    var screenshots: [URL]
    var compact: Bool

    var body: some View {
        let height: CGFloat = compact ? 280 : 400
        let width: CGFloat = compact ? 210 : 185
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(screenshots, id: \.self) { shot in
                    AsyncImage(url: shot) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color(.systemGray5)
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color(.separator), lineWidth: 0.5)
                    )
                }
            }
            .padding(.horizontal, 16)
        }
    }
}
