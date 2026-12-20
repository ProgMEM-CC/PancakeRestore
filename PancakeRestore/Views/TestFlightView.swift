import SwiftUI

// The dedicated TestFlight tab, laid out like the App Store: a large title,
// an invite field that joins betas with the signed-in Apple ID, and the
// enrolled-beta list split the way the official TestFlight app splits it —
// Testing and Previously Tested — with the same action pills the store rows
// use (progress ring, INSTALL, OPEN, cloud download).
//
// Every step behind this UI is real: the Go core talks to Apple's TestFlight
// service with the signed-in Apple ID's session (resolve → accept → catalog →
// FairPlay download), so an invite like testflight.apple.com/join/AbCdEf12
// joins the beta right here and its builds install straight onto this device.
@MainActor
struct TestFlightView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = TestFlightStore.shared
    @ObservedObject private var ledger = InstallLedger.shared
    @State private var inviteCode = ""

    private var testingApps: [TFBetaApp] { store.betas.filter(\.isTesting) }
    private var pastApps: [TFBetaApp] { store.betas.filter { !$0.isTesting } }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("TestFlight")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    if store.loadingList {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.account == nil {
            signedOut
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    inviteCard
                    outcomeBanners
                    betasSections
                    MadeByFooter()
                        .padding(.bottom, 24)
                }
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .readableWidth(background: Color(.systemGroupedBackground))
            .refreshable {
                await store.refreshApps()
            }
            .task {
                await store.refreshApps()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // Apps may have been installed or removed (official TestFlight
                // app, Home Screen) while the user was away.
                InstallLedger.shared.reconcile()
            }
        }
    }

    // MARK: Signed out

    private var signedOut: some View {
        VStack(spacing: 12) {
            Image(systemName: "paperplane")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("TestFlight needs your Apple ID")
                .font(.title3.weight(.semibold))
            Text("Sign in with the same Apple ID you use in the store tab, and you can join betas from invite links and install their builds right here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    // MARK: Invite entry

    private var inviteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Join a beta")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)
            HStack(spacing: 8) {
                TextField("Invite code or link", text: $inviteCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.go)
                    .onSubmit { Task { await store.join(inviteCode) } }
                if !inviteCode.isEmpty {
                    Button {
                        inviteCode = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else if UIPasteboard.general.hasStrings {
                    Button {
                        inviteCode = UIPasteboard.general.string ?? ""
                        Task { await store.join(inviteCode) }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                StorePillButton(title: store.joining ? "" : "Join") {
                    Task { await store.join(inviteCode) }
                }
                .overlay {
                    if store.joining {
                        ProgressView().controlSize(.small)
                    }
                }
                .disabled(store.joining)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.systemBackground)))
            .padding(.horizontal, 16)

            Text("Paste a code or a whole testflight.apple.com/join/… link — the beta is joined with your Apple ID right here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }

    // MARK: Outcome banners

    @ViewBuilder
    private var outcomeBanners: some View {
        if let error = store.joinError {
            banner(text: error, style: .error) {
                store.clearJoinOutcome()
            }
        }
        if let message = store.joinedMessage {
            banner(text: message, style: .success) {
                store.clearJoinOutcome()
            }
        }
        if let listError = store.listError {
            banner(text: listError, style: .error) {
                store.clearListError()
            }
        }
        if let downloadError = store.downloadError {
            banner(text: downloadError.message, style: .error) {
                store.clearDownloadError()
            }
        }
    }

    private func banner(text: String, style: BannerStyle, dismiss: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: style == .error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(style == .error ? Color.orange : Color.green)
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color.primary)
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.systemBackground)))
        .padding(.horizontal, 16)
    }

    private enum BannerStyle { case error, success }

    // MARK: Beta sections

    @ViewBuilder
    private var betasSections: some View {
        if store.betas.isEmpty {
            emptyState
        } else {
            if !testingApps.isEmpty {
                section(title: "Testing", apps: testingApps)
            }
            if !pastApps.isEmpty {
                section(title: "Previously Tested", apps: pastApps)
            }
        }
    }

    private func section(title: String, apps: [TFBetaApp]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(title) · \(apps.count)")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)

            VStack(spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    betaRow(app)
                    if index < apps.count - 1 {
                        AppStoreDivider(inset: 16 + 56 + 12)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.systemBackground)))
            .padding(.horizontal, 16)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "paperplane")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No betas yet")
                .font(.title3.weight(.semibold))
            Text("Paste an invite link above to join a beta with your Apple ID. Its builds install straight onto this device, like the App Store's.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("Refresh") {
                Task { await store.refreshApps() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.blue)
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
    }

    // MARK: Rows

    private func betaRow(_ app: TFBetaApp) -> some View {
        HStack(spacing: 12) {
            AppIcon(url: store.artworkURL(for: app), size: 56)
                .task { store.loadArtwork(for: app) }
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(app.developer ?? app.bundleId ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                buildLine(app)
            }
            Spacer(minLength: 8)
            betaAction(app)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .contextMenu {
            if let build = app.build, !build.whatsNew.isNilOrEmpty {
                Button {
                    UIPasteboard.general.string = build.whatsNew
                } label: {
                    Label("Copy What's New", systemImage: "doc.on.doc")
                }
            }
            Button(role: .destructive) {
                store.remove(app)
            } label: {
                Label("Remove from list", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func buildLine(_ app: TFBetaApp) -> some View {
        if let build = app.build, build.isActive {
            HStack(spacing: 6) {
                Text("Build \(build.displayVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let size = build.sizeText {
                    Text("· \(size)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let days = build.daysUntilExpiry {
                    Text("· \(days)d left")
                        .font(.caption)
                        .foregroundStyle(days <= 7 ? Color.orange : .secondary)
                }
            }
            .lineLimit(1)
        } else if let build = app.build {
            Text("Build \(build.displayVersion) expired")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("No active build")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // The row's action pill, with the store's exact states: progress ring
    // with a stop square while downloading, INSTALL for a finished .ipa,
    // OPEN for an installed app (installed here or by the official app),
    // and the blue Download for an active build.
    @ViewBuilder
    private func betaAction(_ app: TFBetaApp) -> some View {
        if let value = store.progress[app.appId] {
            HStack(spacing: 6) {
                Button {
                    store.cancelDownload(app)
                } label: {
                    ZStack {
                        Circle().stroke(Color.blue.opacity(0.2), lineWidth: 2)
                        if let fraction = value.fraction {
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
                if let fraction = value.fraction {
                    Text("\(Int((fraction * 100).rounded(.down)))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.blue)
                }
            }
        } else if installedNow(app) {
            StorePillButton(title: "Open", filled: false) {
                InstalledApps.openApp(app.bundleId ?? "")
            }
        } else if store.downloaded[app.appId] != nil {
            StorePillButton(title: "Install", systemImage: "arrow.down.app") {
                store.install(app)
            }
        } else if let build = app.build, build.isActive {
            StorePillButton(title: "Download") {
                store.download(app)
            }
        } else {
            StorePillButton(title: "N/A", filled: false) {}
        }
    }

    // Installed on this device: either PancakeRestore installed it (the
    // ledger publishes, so the pill flips the moment an install starts) or
    // the system probe sees it (covers betas installed by the official
    // TestFlight app).
    private func installedNow(_ app: TFBetaApp) -> Bool {
        let bundleID = app.bundleId ?? ""
        guard !bundleID.isEmpty else { return false }
        return ledger.contains(bundleID) || InstalledApps.isInstalled(bundleID)
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        switch self {
        case nil: return true
        case let value?: return value.isEmpty
        }
    }
}
