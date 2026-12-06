import AuthenticationServices
import SwiftUI
import PalmyCore

/// Required account screen after onboarding — one identifier-first flow:
/// Apple/Google create the account on first use, and email walks a single
/// "what's your email" → password-or-create path (Airbnb/Spotify pattern —
/// no sign-in/sign-up split).
struct AccountGateView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @State private var busy: Provider?
    @State private var errorText: String?
    @State private var path: [EmailRoute] = []

    private enum Provider { case apple, google, email }

    enum EmailRoute: Hashable {
        case email
        case password(String, AppEnvironment.EmailCheck)
        case signup(String, AppEnvironment.EmailCheck)
        case provider(AppEnvironment.EmailCheck)
    }


    var body: some View {
        NavigationStack(path: $path) {
            providerHome
                .navigationDestination(for: EmailRoute.self) { route in
                    switch route {
                    case .email:
                        EmailStep(env: env) { mail, check in
                            // The email rides inside the route — reading
                            // sibling @State here races the push.
                            if !check.exists {
                                path.append(.signup(mail, check))
                            } else if check.hasPassword {
                                path.append(.password(mail, check))
                            } else {
                                path.append(.provider(check))
                            }
                        }
                    case .password(let mail, _):
                        PasswordStep(env: env, email: mail)
                    case .signup(let mail, _):
                        SignupStep(env: env, email: mail)
                    case .provider(let check):
                        ProviderOnlyStep(check: check) {
                            providerButton(for: check)
                        }
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    /// The matching provider button on the "this email uses Apple/Google"
    /// step — same handlers as the gate's own buttons.
    @ViewBuilder
    private func providerButton(for check: AppEnvironment.EmailCheck) -> some View {
        if check.providers.contains("apple") {
            SignInWithAppleButton(.continue) { req in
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
        } else {
            googleButton
        }
    }

    // MARK: provider home

    private var providerHome: some View {
        VStack(spacing: 0) {
            Spacer()
            PalmyMascot(state: .happy, size: 96)
            Text("Welcome to Palmy")
                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                .foregroundStyle(PalmyTheme.fg)
                .padding(.top, PalmyTheme.Spacing.lg)
            Text("Sign in or create an account — it only takes a moment.")
                .font(PalmyFont.body)
                .foregroundStyle(PalmyTheme.fgMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.horizontal, 40)
            Spacer()

            VStack(spacing: PalmyTheme.Spacing.sm) {
                SignInWithAppleButton(.continue) { req in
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

                Button {
                    errorText = nil
                    path.append(.email)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "envelope")
                            .frame(width: 20)
                        Text("Continue with email")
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

                if let errorText {
                    Text(errorText)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.danger)
                        .multilineTextAlignment(.center)
                }

                legal
            }
            .padding(.horizontal, PalmyTheme.Spacing.xl)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PalmyTheme.bg.ignoresSafeArea())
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

    // MARK: email steps

    /// Step 1: "What's your email?" — auto-focused field, Continue pinned
    /// above the keyboard, spinner while the check runs.
    private struct EmailStep: View {
        let env: AppEnvironment
        let onCheck: (String, AppEnvironment.EmailCheck) -> Void

        @State private var email = ""
        @State private var checking = false
        @State private var errorText: String?
        @FocusState private var focused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("What's your email?")
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                    .foregroundStyle(PalmyTheme.fg)
                    .padding(.bottom, PalmyTheme.Spacing.lg)
                TextField("Email", text: $email)
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.continue)
                    .onSubmit { submit() }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                    .focused($focused)
                    .accessibilityIdentifier("emailField")
                if let errorText {
                    Text(errorText)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.danger)
                        .padding(.top, 6)
                }
                Spacer()
            }
            .padding(.horizontal, PalmyTheme.Spacing.xl)
            .padding(.top, PalmyTheme.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PalmyTheme.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button(action: submit) {
                    HStack(spacing: 8) {
                        if checking { ProgressView().tint(PalmyTheme.onAccent) }
                        Text(checking ? "Checking…" : "Continue")
                            .font(PalmyFont.body.weight(.semibold))
                            .foregroundStyle(PalmyTheme.onAccent)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(PalmyTheme.accent,
                                in: RoundedRectangle(cornerRadius: 12))
                    .opacity(valid ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(!valid || checking)
                .accessibilityIdentifier("emailContinue")
                .padding(.horizontal, PalmyTheme.Spacing.xl)
                .padding(.bottom, 12)
            }
            .onAppear { focused = true }
        }

        private var valid: Bool {
            email.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]{2,}$"#,
                        options: .regularExpression) != nil
        }

        private func submit() {
            let mail = email.trimmingCharacters(in: .whitespaces)
            guard valid, !checking else { return }
            checking = true
            errorText = nil
            Task {
                defer { checking = false }
                do {
                    onCheck(mail, try await env.checkEmail(mail))
                } catch {
                    errorText = (error as? AppEnvironment.SignInError)?.errorDescription
                        ?? String(localized: "Sign-in failed — try again.")
                }
            }
        }
    }

    /// Step 2a (existing password account): email read-only + "Change",
    /// password field with iCloud Keychain autofill + show/hide eye.
    private struct PasswordStep: View {
        let env: AppEnvironment
        let email: String

        @State private var password = ""
        @State private var showPassword = false
        @State private var busy = false
        @State private var errorText: String?
        @FocusState private var focused: Bool
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("Welcome back")
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                    .foregroundStyle(PalmyTheme.fg)
                HStack(spacing: 6) {
                    Text(email)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .lineLimit(1)
                    Button("Change") { dismiss() }
                        .font(PalmyFont.footnote.weight(.semibold))
                        .foregroundStyle(PalmyTheme.fg)
                        .buttonStyle(.plain)
                }
                .padding(.top, 6)
                .padding(.bottom, PalmyTheme.Spacing.lg)
                HStack(spacing: 0) {
                    Group {
                        if showPassword {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                    }
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fg)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .onSubmit { submit() }
                    .focused($focused)
                    Button { showPassword.toggle() } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(PalmyTheme.fgMuted)
                            .padding(.trailing, 12)
                    }
                    .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }
                .padding(.leading, 14)
                .frame(minHeight: 48)
                .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                if let errorText {
                    Text(errorText)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.danger)
                        .padding(.top, 6)
                }
                Spacer()
            }
            .padding(.horizontal, PalmyTheme.Spacing.xl)
            .padding(.top, PalmyTheme.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PalmyTheme.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button(action: submit) {
                    Text("Sign in")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(PalmyTheme.accent,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .opacity(password.isEmpty ? 0.45 : 1)
                }
                .buttonStyle(.plain)
                .disabled(password.isEmpty || busy)
                .accessibilityIdentifier("emailSubmit")
                .padding(.horizontal, PalmyTheme.Spacing.xl)
                .padding(.bottom, 12)
            }
            .onAppear { focused = true }
        }

        private func submit() {
            guard !password.isEmpty, !busy else { return }
            busy = true
            errorText = nil
            Task {
                defer { busy = false }
                do {
                    try await env.signInWithPassword(email: email,
                                                     password: password)
                } catch {
                    errorText = (error as? AppEnvironment.SignInError)?.errorDescription
                        ?? String(localized: "Sign-in failed — try again.")
                }
            }
        }
    }

    /// Step 2b (new email): "Create your account" — optional name,
    /// strong-password suggestions, live length hint.
    private struct SignupStep: View {
        let env: AppEnvironment
        let email: String

        @State private var name = ""
        @State private var password = ""
        @State private var busy = false
        @State private var errorText: String?
        @FocusState private var focus: Field?
        private enum Field { case name, password }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("Create your account")
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                    .foregroundStyle(PalmyTheme.fg)
                Text(email)
                    .font(PalmyFont.footnote)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .padding(.top, 6)
                    .padding(.bottom, PalmyTheme.Spacing.lg)
                VStack(spacing: PalmyTheme.Spacing.sm) {
                    TextField("Name (optional)", text: $name)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .textContentType(.name)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                        .focused($focus, equals: .name)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                    SecureField("New password", text: $password)
                        .font(PalmyFont.body)
                        .foregroundStyle(PalmyTheme.fg)
                        .textContentType(.newPassword)
                        .submitLabel(.go)
                        .onSubmit { submit() }
                        .focused($focus, equals: .password)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(PalmyTheme.border, lineWidth: 0.5))
                }
                HStack(spacing: 6) {
                    Image(systemName: password.count >= 8 ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(password.count >= 8
                                         ? PalmyTheme.accent : PalmyTheme.fgMuted)
                    Text("At least 8 characters")
                        .font(PalmyFont.caption)
                        .foregroundStyle(password.count >= 8
                                         ? PalmyTheme.fg : PalmyTheme.fgMuted)
                }
                .padding(.top, 6)
                if let errorText {
                    Text(errorText)
                        .font(PalmyFont.footnote)
                        .foregroundStyle(PalmyTheme.danger)
                        .padding(.top, 6)
                }
                Spacer()
            }
            .padding(.horizontal, PalmyTheme.Spacing.xl)
            .padding(.top, PalmyTheme.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PalmyTheme.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Button(action: submit) {
                    Text("Create account")
                        .font(PalmyFont.body.weight(.semibold))
                        .foregroundStyle(PalmyTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(PalmyTheme.accent,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .opacity(password.count >= 8 ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .disabled(password.count < 8 || busy)
                .accessibilityIdentifier("emailSubmit")
                .padding(.horizontal, PalmyTheme.Spacing.xl)
                .padding(.bottom, 12)
            }
            .onAppear { focus = .name }
        }

        private func submit() {
            guard password.count >= 8, !busy else { return }
            busy = true
            errorText = nil
            Task {
                defer { busy = false }
                do {
                    try await env.signUpWithPassword(
                        email: email, password: password,
                        name: name.isEmpty ? nil : name)
                } catch {
                    errorText = (error as? AppEnvironment.SignInError)?.errorDescription
                        ?? String(localized: "Sign-in failed — try again.")
                }
            }
        }
    }

    /// Step 2c (email belongs to an Apple/Google-only account): route the
    /// user back to that provider's button.
    private struct ProviderOnlyStep: View {
        let check: AppEnvironment.EmailCheck
        @ViewBuilder var button: () -> AnyView

        init(check: AppEnvironment.EmailCheck,
             @ViewBuilder button: @escaping () -> some View) {
            self.check = check
            self.button = { AnyView(button()) }
        }

        private var providerName: String {
            check.providers.contains("apple") ? "Apple"
                : check.providers.contains("google") ? "Google"
                : (check.providers.first ?? "")
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("This email uses Sign in with \(providerName)")
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 26))
                    .foregroundStyle(PalmyTheme.fg)
                    .fixedSize(horizontal: false, vertical: true)
                Text("No password is set on this account — continue with the same button you used before.")
                    .font(PalmyFont.body)
                    .foregroundStyle(PalmyTheme.fgMuted)
                    .padding(.top, 8)
                button()
                    .padding(.top, PalmyTheme.Spacing.lg)
                Spacer()
            }
            .padding(.horizontal, PalmyTheme.Spacing.xl)
            .padding(.top, PalmyTheme.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PalmyTheme.bg.ignoresSafeArea())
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
