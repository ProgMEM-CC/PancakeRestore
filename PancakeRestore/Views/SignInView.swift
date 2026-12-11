import SwiftUI

@MainActor
struct SignInView: View {
    @Environment(AppModel.self) private var model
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
                    Text("Your Apple ID is sent only to Apple. PancakeRestore keeps it on this device, encrypted, so it can sign in again when Apple asks.")
                }

                if let error = model.loginError {
                    Section {
                        Text(error).foregroundStyle(model.needsCode ? Color.primary : Color.red)
                    }
                }

                if model.signingIn {
                    Section {
                        ProgressCard(progress: model.signInProgress, bytesPerSecond: model.signInSpeed)
                    } footer: {
                        if model.signInProgress.phase == "downloadingComponents" {
                            Text("Only the first sign-in downloads these, straight from Apple. Keep PancakeRestore open.")
                        }
                    }
                }

                Section {
                    Button {
                        Task { await model.signIn(email: email, password: password, code: code) }
                    } label: {
                        Text(model.needsCode ? "Verify" : "Sign In")
                    }
                    .disabled(email.isEmpty || password.isEmpty || model.signingIn || (model.needsCode && code.count < 6))
                }

                Section {
                } footer: {
                    MadeByFooter()
                }
            }
            .navigationTitle("Sign In")
            .onChange(of: model.needsCode) { _, needed in codeFocused = needed }
        }
    }
}
