import SwiftUI

// The dedicated TestFlight tab: an airplane-blue page where public invite
// codes are redeemed today, and the Apple ID's enrolled betas, device
// registration and build downloads plug in as the kit's endpoints come
// alive. The layout mirrors the store's pages: large title, grouped cards,
// App Store pills.
@MainActor
struct TestFlightView: View {
    @ObservedObject private var store = TestFlightStore.shared
    @ObservedObject private var ledger = InstallLedger.shared
    @State private var inviteCode = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("TestFlight")
                .navigationBarTitleDisplayMode(.large)
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                statusBanner
                inviteCard

                if let error = store.redeemError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }
                if let message = store.statusText {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
                if store.lastRedemption != nil {
                    Button {
                        store.joinInOfficialApp()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "paperplane.circle.fill")
                                .font(.system(size: 18))
                            Text("Join in the TestFlight app")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                }

                if store.betas.isEmpty {
                    emptyState
                } else {
                    betasSection
                }

                if let error = store.downloadError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 16)
                }

                MadeByFooter()
                    .padding(.bottom, 24)
            }
            .padding(.top, 8)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .readableWidth(background: Color(.systemGroupedBackground))
        .refreshable {
            // The enrolled-beta list is pending capture; refresh only
            // re-redeems a pasted code, which the public API serves today.
            if !inviteCode.isEmpty { await store.redeem(code: inviteCode) }
        }
    }

    // MARK: Status + invite entry

    private var statusBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 24))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Unofficial TestFlight client")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text("Public invite codes are verified live against Apple's join page; the official app then joins the beta with your Apple ID.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(
            LinearGradient(colors: [Color(red: 0.15, green: 0.35, blue: 1.0), Color(red: 0.0, green: 0.15, blue: 0.75)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)))
        .padding(.horizontal, 16)
    }

    private var inviteCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Redeem an invite")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)
            HStack(spacing: 8) {
                TextField("Invite code, e.g. AbC12dEf", text: $inviteCode)
                    .textInputAutocapitalization(.none)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { Task { await store.redeem(code: inviteCode) } }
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
                        Task { await store.redeem(code: inviteCode) }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                StorePillButton(title: store.redeeming ? "" : "Redeem") {
                    Task { await store.redeem(code: inviteCode) }
                }
                .overlay {
                    if store.redeeming {
                        ProgressView().controlSize(.small)
                    }
                }
                .disabled(store.redeeming)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.systemBackground)))
            .padding(.horizontal, 16)

            Text("Paste a code or a whole testflight.apple.com/join/… link — the code is read out of the link for you.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "paperplane")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No betas yet")
                .font(.title3.weight(.semibold))
            Text("Paste a public invite code above to join a beta. Builds you download install straight onto this device, like the App Store's.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
    }

    // MARK: Beta list

    private var betasSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(store.betas.count == 1 ? "1 beta" : "\(store.betas.count) betas")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16)

            VStack(spacing: 0) {
                ForEach(Array(store.betas.enumerated()), id: \.element.id) { index, app in
                    betaRow(app)
                    if index < store.betas.count - 1 {
                        AppStoreDivider(inset: 16 + 56 + 12)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.systemBackground)))
            .padding(.horizontal, 16)
        }
    }

    private func betaRow(_ app: TFBetaApp) -> some View {
        HStack(spacing: 12) {
            AppIcon(url: app.iconURL, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(app.developer.isEmpty ? app.bundleId : app.developer)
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
            Button(role: .destructive) {
                store.remove(app)
            } label: {
                Label("Remove beta", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func buildLine(_ app: TFBetaApp) -> some View {
        if let build = app.latestBuild, build.isActive {
            HStack(spacing: 6) {
                Text("Build \(build.displayVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let days = build.daysUntilExpiry {
                    Text("· \(days)d left")
                        .font(.caption)
                        .foregroundStyle(days <= 7 ? Color.orange : .secondary)
                }
            }
        } else if app.latestBuild != nil {
            Text("Latest build expired")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("Build info pending capture verification")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // The row's action pill, following the store's states: progress ring with
    // a stop square while downloading, INSTALL when the .ipa is ready, OPEN
    // once the app is on the device, DOWNLOAD for an active build.
    @ViewBuilder
    private func betaAction(_ app: TFBetaApp) -> some View {
        if let value = store.progress[app.bundleId] {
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
        } else if ledger.contains(app.bundleId) {
            StorePillButton(title: "Open", filled: false) {
                InstalledApps.openApp(app.bundleId)
            }
        } else if store.downloaded[app.bundleId] != nil {
            StorePillButton(title: "Install", systemImage: "arrow.down.app") {
                Task { await store.install(app) }
            }
        } else if let build = app.latestBuild, build.isActive {
            StorePillButton(title: "Download") {
                store.download(app)
            }
        } else {
            StorePillButton(title: "N/A", filled: false) {
                store.downloadError = TestFlightError.manifestUnavailable(
                    "no active build is published for this beta right now").localizedDescription
            }
        }
    }
}
