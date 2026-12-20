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

// The App Store's pill button: a blue capsule reading Get in light mode, a
// grey capsule with blue text in dark mode (exactly like the store's dark
// screenshots), or the grey OPEN-style capsule for apps already owned.
struct StorePillButton: View {
    var title: String
    var systemImage: String?
    var filled: Bool
    var action: () -> Void

    @Environment(\.colorScheme) private var scheme

    init(title: String, systemImage: String? = nil, filled: Bool = true, action: @escaping () -> Void = {}) {
        self.title = title
        self.systemImage = systemImage
        self.filled = filled
        self.action = action
    }

    // Dark mode: the store shows its action pills as a grey capsule with the
    // label in blue, on both free and paid rows.
    private var greyStyle: Bool { scheme == .dark }

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.footnote.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(filled && !greyStyle ? Color.white : Color.blue)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .frame(minWidth: 66)
            .background(Capsule().fill(filled && !greyStyle ? Color.blue : Color(.systemGray5)))
            .opacity(filled && !greyStyle ? 1 : 0.92)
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
            Text("Get")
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
            Button {
                Haptics.light()
                action()
            } label: {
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
            Button {
                Haptics.light()
                action()
            } label: {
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
            Image(systemName: "mic.fill")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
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
        Button {
            Haptics.light()
            action()
        } label: {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.blue)
                .frame(width: 44, height: 32)
        }
        .buttonStyle(.plain)
    }
}

// The action pill shared by every row in the store: search results, chart
// rows and cards. It follows the App Store's states exactly:
//   • downloading this app → the progress ring with a stop square,
//   • GET is working for this app → the grey spinner pill,
//   • installed on this device → the grey OPEN pill that brings it forward,
//   • downloaded but not installed yet → the blue INSTALL pill,
//   • free and not owned → the blue GET pill that gets the licence and
//     downloads the newest version without opening any page,
//   • paid → the price, which explains that PancakeRestore never buys apps.
struct StoreActionPill: View {
    var app: AppSummary
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ledger = InstallLedger.shared
    @State private var installed = false

    // Installed right now: either the tool recorded the install (the ledger
    // publishes, so every pill flips to OPEN the moment an install starts),
    // or the system-level probe from .task sees it.
    private var installedNow: Bool {
        ledger.contains(app.bundleId) || installed
    }

    var body: some View {
        Group {
            if model.downloading != nil, model.app?.id == app.id {
                ActiveDownloadRing { model.cancelDownload() }
            } else if model.directWorking == app.id {
                StorePillProgress()
            } else if installedNow {
                StorePillButton(title: "Open", filled: false) {
                    InstalledApps.openApp(app.bundleId)
                }
            } else if let package = model.lastDownload,
                      package.bundleId == app.bundleId, model.downloading == nil {
                StorePillButton(title: "Install", systemImage: "arrow.down.app") {
                    install(package)
                }
            } else if app.isFreeApp {
                StorePillButton(title: "Get") {
                    Task { await model.getDirect(app) }
                }
            } else {
                StorePillButton(title: app.price.isEmpty ? "Get" : app.price) {
                    model.storeAlert = "This app costs money. Get it once from the App Store with this Apple ID; PancakeRestore never buys paid apps."
                }
            }
        }
        .task(id: app.id) {
            installed = InstalledApps.isInstalled(app.bundleId)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // Back from the Home Screen (where the app may have been
            // deleted): probe again so the pill can't promise OPEN for an
            // app that's gone.
            installed = InstalledApps.isInstalled(app.bundleId)
        }
    }

    private func install(_ package: DownloadedPackage) {
        do {
            try InstallServer.shared.install(
                ipa: URL(filePath: package.path),
                bundleID: package.bundleId,
                version: package.displayVersion,
                title: package.name.isEmpty ? package.bundleId : package.name)
        } catch {
            model.storeAlert = error.localizedDescription
        }
    }
}

// The quick actions every store row offers on long press, the way the App
// Store rows do: favourite, share, and a link out to Apple's page.
extension View {
    func storeContextMenu(
        _ app: AppSummary,
        isFavourite: Bool,
        toggleFavourite: @escaping () -> Void
    ) -> some View {
        contextMenu {
            Button {
                toggleFavourite()
            } label: {
                Label(
                    isFavourite ? "Remove from Favourites" : "Add to Favourites",
                    systemImage: isFavourite ? "star.slash" : "star"
                )
            }
            if let url = URL(string: "https://apps.apple.com/app/id\(app.id)"), app.id != 0 {
                ShareLink(item: url) {
                    Label("Share App", systemImage: "square.and.arrow.up")
                }
                Link(destination: url) {
                    Label("View on apple.com", systemImage: "safari")
                }
            }
            Button {
                UIPasteboard.general.string = app.id == 0 ? app.bundleId : String(app.id)
            } label: {
                Label("Copy App ID", systemImage: "number")
            }
            if !app.bundleId.isEmpty {
                Button {
                    UIPasteboard.general.string = app.bundleId
                } label: {
                    Label("Copy Bundle ID", systemImage: "doc.on.doc")
                }
            }
        }
    }
}

// The top-corner items on every store page: a small progress ring while
// something is downloading (tap it to reach Downloads, exactly like the App
// Store's activity indicator) and the profile button that opens the account
// sheet.
struct StoreAvatar: View {
    var name: String
    var email: String
    var size: CGFloat = 30

    private var initial: String {
        let source = name.isEmpty ? email : name
        return source.first.map { String($0).uppercased() } ?? "?"
    }

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.72, blue: 1.0), Color(red: 0.13, green: 0.44, blue: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay(
                Text(initial)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}

struct StoreTrailingItems: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = DownloadProgressStore.shared

    var body: some View {
        HStack(spacing: 10) {
            if model.downloading != nil {
                Button {
                    model.sheet = .downloads
                } label: {
                    ZStack {
                        Circle()
                            .stroke(Color.blue.opacity(0.2), lineWidth: 2.5)
                        if let fraction = store.download.fraction {
                            Circle()
                                .trim(to: fraction)
                                .stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                    }
                    .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .animation(.easeOut(duration: 0.25), value: store.download.fraction)
            }

            Button {
                model.sheet = .account
            } label: {
                StoreAvatar(name: model.account?.name ?? "", email: model.account?.email ?? "")
            }
            .buttonStyle(.plain)
        }
    }
}

// One cell of the product page's info strip: a small grey label on top, the
// big value under it, and an optional line below that (stars, a category or
// a developer name), exactly like the store's RATINGS | AGE RATING | CHART |
// DEVELOPER strip. A cell with an action is a button, the way the store's
// DEVELOPER cell opens the developer's page.
struct ProductInfoEntry {
    var label: String
    var value: String
    var subvalue: String = ""
    var symbol: String?
    var showsStars: Bool
    var action: (() -> Void)?

    init(label: String, value: String, subvalue: String = "", symbol: String? = nil, showsStars: Bool = false, action: (() -> Void)? = nil) {
        self.label = label
        self.value = value
        self.subvalue = subvalue
        self.symbol = symbol
        self.showsStars = showsStars
        self.action = action
    }
}

// The product page's info strip, laid out like the store's: cells of equal
// width with hairlines between them. Cells with an action are tappable.
struct ProductInfoStrip: View {
    var entries: [ProductInfoEntry]
    var redacted: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(Color(.separator))
                        .frame(width: 0.5)
                        .frame(maxHeight: 64)
                }
                entryCell(entries[index])
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func entryCell(_ entry: ProductInfoEntry) -> some View {
        let cell = HStack {
            VStack(alignment: .center, spacing: 3) {
                Text(entry.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let symbol = entry.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 26))
                        .foregroundStyle(.primary)
                } else {
                    Text(entry.value)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                if entry.showsStars {
                    StarsRow(rating: Double(entry.value) ?? 0, compact: true)
                } else if !entry.subvalue.isEmpty {
                    Text(entry.subvalue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .redacted(reason: redacted ? .placeholder : [])
        }

        if let action = entry.action, !redacted {
            Button {
                Haptics.light()
                action()
            } label: {
                cell
            }
            .buttonStyle(.plain)
        } else {
            cell
        }
    }
}

// The store's little star row: five stars matching the rating, optionally
// followed by the count text ("71K").
struct StarsRow: View {
    var rating: Double
    var count: String?
    var compact: Bool

    init(rating: Double, count: String? = nil, compact: Bool = false) {
        self.rating = rating
        self.count = count
        self.compact = compact
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Image(systemName: Self.starSymbol(filling: rating, position: index))
                    .font(.system(size: compact ? 9 : 11))
                    .foregroundStyle(Color.blue)
            }
            if let count {
                Text(count)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
        }
    }

    // star.leading.half.filled renders half stars; the last star shows a
    // half only when the rating's decimal is 0.25-0.75 around it.
    private static func starSymbol(filling rating: Double, position: Int) -> String {
        let value = rating - Double(position)
        if value >= 0.75 { return "star.fill" }
        if value >= 0.25 { return "star.leadinghalf.filled" }
        return "star"
    }
}

// The store's chart badge in its rows: a rounded box around the rank ("No. 4")
// followed by the category name.
struct ChartRankBadge: View {
    var rank: Int
    var category: String

    var body: some View {
        HStack(spacing: 5) {
            Text("No. \(rank)")
                .font(.caption.weight(.medium).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color(.separator), lineWidth: 1)
                )
            Text(category)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

// The three-screenshot strip under a search result, exactly like the store's
// result rows.
struct ScreenshotStrip: View {
    var screenshots: [URL]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(screenshots.indices, id: \.self) { index in
                    AsyncImage(url: screenshots[index]) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color(.systemGray5)
                    }
                    .frame(width: 108, height: 196)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color(.separator), lineWidth: 0.5)
                    )
                }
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
// horizontal strip. Tapping a screenshot opens it full screen, like the
// store's preview viewer.
struct ScreenshotCarousel: View {
    var screenshots: [URL]
    var compact: Bool
    var onTap: ((Int) -> Void)?

    init(screenshots: [URL], compact: Bool, onTap: ((Int) -> Void)? = nil) {
        self.screenshots = screenshots
        self.compact = compact
        self.onTap = onTap
    }

    var body: some View {
        let height: CGFloat = compact ? 380 : 505
        let width: CGFloat = compact ? 260 : 243
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(screenshots.indices, id: \.self) { index in
                    AsyncImage(url: screenshots[index]) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color(.systemGray5)
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(Color(.separator), lineWidth: 0.5)
                    )
                    .onTapGesture { onTap?(index) }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

// The full-screen screenshot viewer opened from the product page: swipeable
// pages on black with a close button, exactly like the App Store's preview.
@MainActor
struct ScreenshotViewer: View {
    var screenshots: [URL]
    var startIndex: Int
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(screenshots.indices, id: \.self) { index in
                    AsyncImage(url: screenshots[index]) { image in
                        image
                            .resizable()
                            .scaledToFit()
                    } placeholder: {
                        ProgressView()
                            .tint(.white)
                    }
                    .padding(.vertical, 24)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.trailing, 16)
                    .padding(.top, 10)
            }
            .buttonStyle(.plain)
        }
        .onAppear { index = startIndex }
    }
}
