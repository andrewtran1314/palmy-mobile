import AuthenticationServices
import SwiftUI
import PalmyCore

/// Required account screen after onboarding — Apple, Google and email are
/// offered equally (Sign in with Apple is at least as prominent as Google,
/// per guideline 4.8). First sign-in creates the account; OAuth and the
/// password endpoints make sign-up and sign-in one flow.
struct AccountGateView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @State private var busy: Provider?
    @State private var emailMode = false
    @State private var emailTab = 0          // 0 sign in · 1 sign up
    @State private var email = ""
    @State private var password = ""
    @State private var name = ""
    @State private var showPassword = false
    @State private var errorText: String?
    @FocusState private var focus: Field?

    private enum Provider { case apple, google, email }
    private enum Field { case name, email, password }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            PalmyMascot(state: .happy, size: 96)
            Text("Create your Palmy account")
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.top, PalmyTheme.Spacing.lg)
            Text("Your things stay safe and sync across your devices.")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fgMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.horizontal, 40)
            Spacer()

            VStack(spacing: PalmyTheme.Spacing.sm) {
                SignInWithAppleButton(.signUp) { req in
                    appleNonce = AppleSignIn.rawNonce()
                    req.requestedScopes = [.fullName, .email]
                    req.nonce = AppleSignIn.sha256Hex(appleNonce)
                } onCompletion: { result in
                    handleApple(result)
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("continueWithApple")

                googleButton

                Button { withAnimation { emailMode.toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "envelope")
                            .frame(width: 20)
                        Text(busy == .email ? "One moment…" : "Continue with email")
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fg)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(PalmyTheme.surface,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("continueWithEmail")

                if emailMode { emailForm }

                if let errorText {
                    Text(errorText)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.danger)
                        .multilineTextAlignment(.center)
                }

                Text("Already have an account? Sign in")
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .onTapGesture {
                        emailMode = true
                        emailTab = 0
                    }

                legal
            }
            .padding(.horizontal, PalmyTheme.Spacing.xl)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PalmyTheme.bg.ignoresSafeArea())
        .interactiveDismissDisabled()
    }

    // MARK: providers

    @State private var appleNonce = ""

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        guard busy == nil else { return }
        busy = .apple
        errorText = nil
        Task {
            defer { busy = nil }
            do {
                let auth = try result.get()
                guard let cred = auth.credential as? ASAuthorizationAppleIDCredential
                else { return }
                let payload = try AppleSignIn.credential(from: cred, nonce: appleNonce)
                try await env.signInWithApple(credential: payload)
            } catch let e as ASAuthorizationError where e.code == .canceled {
                // user dismissed the sheet — quiet
            } catch {
                #if DEBUG
                let code = (error as? ASAuthorizationError)?.code.rawValue
                print("[signin] apple failed: \(code.map(String.init) ?? "-") \(error)")
                #endif
                if let urlError = error as? URLError {
                    errorText = urlError.networkUnavailableReason != nil
                        ? String(localized: "No connection — try again when you're back online.")
                        : String(localized: "Apple sign-in isn't available right now.")
                } else if let signInError = error as? AppEnvironment.SignInError {
                    errorText = signInError.errorDescription
                } else {
                    // ASAuthorization failures (missing entitlement etc.) and
                    // Worker rejections land here.
                    errorText = String(localized: "Apple sign-in isn't available right now.")
                }
            }
        }
    }

    private var googleButton: some View {
        Button {
            guard busy == nil else { return }
            busy = .google
            errorText = nil
            Task {
                defer { busy = nil }
                do {
                    try await env.signInWithGoogle()
                } catch {
                    errorText = String(localized: "Sign-in failed — try again.")
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image("ic-google").resizable().frame(width: 20, height: 20)
                Text(busy == .google ? "Signing in…" : "Continue with Google")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("continueWithGoogle")
    }

    // MARK: email form

    private var emailForm: some View {
        VStack(spacing: PalmyTheme.Spacing.sm) {
            Picker("", selection: $emailTab) {
                Text("Sign in").tag(0)
                Text("Sign up").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.top, 4)

            if emailTab == 1 {
                field("Name (optional)", text: $name, f: .name)
                    .textContentType(.name)
                    .submitLabel(.next)
            }
            field("Email", text: $email, f: .email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack {
                if showPassword {
                    field("Password", text: $password, f: .password, secure: false)
                } else {
                    field("Password", text: $password, f: .password, secure: true)
                }
            }
            .overlay(alignment: .trailing) {
                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .padding(.trailing, 12)
                }
                .accessibilityLabel(showPassword ? "Hide password" : "Show password")
            }

            Button { submitEmail() } label: {
                Text(emailTab == 1
                     ? String(localized: "Create account")
                     : String(localized: "Sign in"))
                    .font(PalmyFont.body.weight(.semibold))
                    .foregroundStyle(PalmyTheme.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(PalmyTheme.accent,
                                in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(busy != nil)
            .accessibilityIdentifier("emailSubmit")
        }
        .onSubmit {
            switch focus {
            case .name: focus = .email
            case .email: focus = .password
            case .password, nil: submitEmail()
            }
        }
    }

    private func field(_ titleKey: LocalizedStringKey, text: Binding<String>,
                       f: Field, secure: Bool = false) -> some View {
        Group {
            if secure {
                SecureField(titleKey, text: text)
            } else {
                TextField(titleKey, text: text)
            }
        }
        .font(PalmyFont.body)
        .foregroundStyle(PalmyTheme.fg)
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
        .focused($focus, equals: f)
    }

    private func submitEmail() {
        guard busy == nil else { return }
        errorText = nil
        let mail = email.trimmingCharacters(in: .whitespaces)
        guard !mail.isEmpty, !password.isEmpty else { return }
        busy = .email
        Task {
            defer { busy = nil }
            do {
                if emailTab == 1 {
                    try await env.signUpWithPassword(
                        email: mail, password: password,
                        name: name.isEmpty ? nil : name)
                } else {
                    try await env.signInWithPassword(email: mail, password: password)
                }
            } catch {
                errorText = (error as? AppEnvironment.SignInError)?.errorDescription
                    ?? String(localized: "Sign-in failed — try again.")
            }
        }
    }

    // MARK: legal

    private var legal: some View {
        // TODO(owner): replace placeholder URLs before release.
        Text("By continuing you agree to our [Terms](https://palmy.app/terms) and [Privacy Policy](https://palmy.app/privacy).")
            .font(PalmyFont.caption)
            .foregroundStyle(PalmyTheme.fgMuted)
            .multilineTextAlignment(.center)
            .tint(PalmyTheme.accent)
            .padding(.top, 4)
    }
}
