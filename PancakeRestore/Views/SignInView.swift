import SwiftUI

@MainActor
struct SignInView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var progress = DownloadProgressStore.shared
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Apple ID", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                    if model.needsCode {
                        TextField("6-digit code", text: $code)
                            .textContentType(.oneTimeCode)
                            .keyboardType(.numberPad)
                            .focused($codeFocused)
                    }
                } footer: {
                    Text("Your Apple ID is sent only to Apple.")
                }

                Section {
                    Toggle("Remember password", isOn: $model.rememberPassword)
                } footer: {
                    Text(model.rememberPassword
                         ? "Kept encrypted on this device so PancakeRestore can sign you back in when Apple asks."
                         : "Never stored. You'll need to sign in again each time Apple ends your session.")
                }

                if let error = model.loginError {
                    Section {
                        Text(error).foregroundStyle(model.needsCode ? Color.primary : Color.red)
                    }
                }

                if model.keychainCorrupt {
                    Section {
                        Button(role: .destructive) {
                            Task { await model.removeKeychainFile() }
                        } label: {
                            Label("Remove damaged keychain file", systemImage: "trash")
                        }
                    } footer: {
                        Text("Sign-in data on this device can no longer be decrypted, for example after restoring a backup. Removing the file clears it, then sign in again.")
                    }
                }

                if model.signingIn {
                    Section {
                        ProgressCard(kind: .signIn)
                    } footer: {
                        if progress.signIn.phase == "downloadingComponents" {
                            Text("Only the first sign-in downloads these, straight from Apple. Keep PancakeRestore open.")
                        }
                    }
                }

                Section {
                    Button {
                        Task { await model.signIn(email: email, password: password, code: code) }
                    } label: {
                        Text(model.needsCode ? "Verify" : "Sign In")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                Capsule().fill(Color.blue.opacity(signInEnabled ? 1 : 0.45))
                            )
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .disabled(!signInEnabled)
                } footer: {
                    Text("Your Apple ID is sent only to Apple.")
                }
                .listRowSeparator(.hidden)

                Section {
                } footer: {
                    MadeByFooter()
                }
                .listRowSeparator(.hidden)
            }
            .listStyle(.insetGrouped)
            .readableWidth()
            .navigationTitle("Sign In")
            .onChange(of: model.needsCode) { needed in codeFocused = needed }
        }
    }

    private var signInEnabled: Bool {
        !email.isEmpty && !password.isEmpty && !model.signingIn && (!model.needsCode || code.count >= 6)
    }
}
