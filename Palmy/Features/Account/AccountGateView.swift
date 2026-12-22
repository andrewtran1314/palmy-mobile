import AuthenticationServices
import SwiftUI

struct AccountGateView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var colorScheme
    @State private var path: [EmailRoute] = []
    @State private var busy: Provider?
    @State private var errorText: String?
    @State private var appleNonce = ""
    @ScaledMetric(relativeTo: .body) private var buttonHeight: CGFloat = 52

    private enum Provider { case apple, google }

    private enum EmailRoute: Hashable {
        case email
        case code(String, AppEnvironment.EmailChallenge)
        case password(String)
    }

    var body: some View {
        NavigationStack(path: $path) {
            providerHome
                .navigationDestination(for: EmailRoute.self) { route in
                    switch route {
                    case .email:
                        EmailStep(env: env) { email, challenge in
                            path.append(.code(email, challenge))
                        } onPassword: { email in
                            path.append(.password(email))
                        }
                    case .code(let email, let challenge):
                        CodeStep(env: env, email: email, challenge: challenge)
                    case .password(let email):
                        PasswordStep(env: env, email: email)
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    private var providerHome: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 36)
                    VStack(spacing: 16) {
                        HStack(spacing: 10) {
                            PalmyMascot(state: .happy, size: 34)
                                .accessibilityHidden(true)
                            Text("Palmy")
                                .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 24, relativeTo: .title2))
                        }
                        Text("Less to remember.")
                            .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 40, relativeTo: .largeTitle))
                            .tracking(-0.9)
                            .accessibilityAddTraits(.isHeader)
                        Text("Save notes, files and meetings.\nFind what matters when you need it.")
                            .font(PalmyFont.body)
                            .foregroundStyle(PalmyTheme.fgMuted)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 40)
                    VStack(spacing: 8) {
                        SignInWithAppleButton(.continue) { request in
                            appleNonce = AppleSignIn.rawNonce()
                            request.requestedScopes = [.fullName, .email]
                            request.nonce = AppleSignIn.sha256Hex(appleNonce)
                        } onCompletion: { result in
                            handleApple(result)
                        }
                        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                        .frame(height: buttonHeight)
                        .clipShape(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
                        .accessibilityIdentifier("continueWithApple")

                        providerButton(busy == .google ? "Signing in…" : "Continue with Google",
                                       id: "continueWithGoogle", action: handleGoogle) {
                            Image("ic-google").resizable().frame(width: 18, height: 18)
                        }
                        providerButton("Continue with email", id: "continueWithEmail") {
                            errorText = nil
                            path.append(.email)
                        } icon: {
                            Image(systemName: "envelope").font(.system(size: 17, weight: .medium))
                        }
                    }
                    .disabled(busy != nil)
                    if let errorText { GateError(message: errorText).padding(.top, 12) }
                    Text("By continuing you agree to our [Terms](\(env.legalURL("terms"))) and [Privacy Policy](\(env.legalURL("privacy"))).")
                        .font(PalmyFont.caption)
                        .foregroundStyle(PalmyTheme.fgMuted)
                        .multilineTextAlignment(.center)
                        .tint(PalmyTheme.fg)
                        .padding(.top, 24)
                }
                .frame(maxWidth: 440)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .foregroundStyle(PalmyTheme.fg)
        .background(PalmyTheme.bg.ignoresSafeArea())
    }

    private func providerButton<Icon: View>(_ title: LocalizedStringKey, id: String,
                                            action: @escaping () -> Void,
                                            @ViewBuilder icon: () -> Icon) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon().frame(width: 20).accessibilityHidden(true)
                Text(title).font(PalmyFont.body.weight(.semibold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(PalmyTheme.fg)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: buttonHeight)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.fgMuted, lineWidth: 1))
        }
        .buttonStyle(GatePress())
        .accessibilityIdentifier(id)
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        guard busy == nil else { return }
        busy = .apple
        errorText = nil
        Task {
            defer { busy = nil }
            do {
                let auth = try result.get()
                guard let credential = auth.credential as? ASAuthorizationAppleIDCredential else { return }
                try await env.signInWithApple(credential: AppleSignIn.credential(from: credential, nonce: appleNonce))
            } catch let error as ASAuthorizationError where error.code == .canceled {
                return
            } catch {
                errorText = signInMessage(error)
            }
        }
    }

    private func handleGoogle() {
        guard busy == nil else { return }
        busy = .google
        errorText = nil
        Task {
            defer { busy = nil }
            do { try await env.signInWithGoogle() }
            catch { errorText = signInMessage(error) }
        }
    }
}

private struct EmailStep: View {
    let env: AppEnvironment
    let onCode: (String, AppEnvironment.EmailChallenge) -> Void
    let onPassword: (String) -> Void

    @State private var email = ""
    @State private var busy = false
    @State private var error: String?
    @State private var retryAt = Date.distantPast
    @FocusState private var focused: Bool

    var body: some View {
        GateForm(title: "What's your email?", submit: {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                GateSubmit(title: "Send code", id: "emailContinue", busy: busy,
                           enabled: email.contains("@") && retryAt <= timeline.date, action: send)
            }
        }) {
            Text("We’ll email you a six-digit code. No password needed.")
                .foregroundStyle(PalmyTheme.fgMuted)
            TextField("Email", text: $email)
                .authEmailField()
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(send)
                .accessibilityIdentifier("emailField")
            if let error { GateError(message: error) }
            Button("Use an existing password") {
                onPassword(email.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .gateLink()
            .accessibilityIdentifier("existingPassword")
            .disabled(busy)
        }
        .onAppear { focused = true }
        .navigationBarBackButtonHidden(busy)
    }

    private func send() {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, retryAt <= .now, address.contains("@") else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let challenge = try await env.requestEmailCode(email: address)
                onCode(address, challenge)
            } catch {
                if case .rateLimited(let seconds) = error as? AppEnvironment.SignInError {
                    retryAt = .now.addingTimeInterval(Double(seconds ?? 60))
                }
                self.error = signInMessage(error)
            }
        }
    }
}

private struct CodeStep: View {
    let env: AppEnvironment
    let email: String

    @State private var challenge: AppEnvironment.EmailChallenge
    @State private var resendAt: Date
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false
    @State private var resending = false
    @State private var usable = true
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(env: AppEnvironment, email: String, challenge: AppEnvironment.EmailChallenge) {
        self.env = env
        self.email = email
        _challenge = State(initialValue: challenge)
        _resendAt = State(initialValue: .now.addingTimeInterval(Double(challenge.resendAfter)))
    }

    var body: some View {
        GateForm(title: "Check your email", submit: {
            GateSubmit(title: "Verify and sign in", id: "verifyEmailCode", busy: busy,
                       enabled: usable && code.count == 6 && !resending, action: verify)
        }) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enter the six-digit code sent to:")
                    .foregroundStyle(PalmyTheme.fgMuted)
                Text(email)
                    .fontWeight(.semibold)
                    .textSelection(.enabled)
            }
            TextField("000000", text: $code)
                .font(PalmyFont.bvp(PalmyFont.BVP.semibold, size: 32, relativeTo: .title))
                .tracking(8)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .focused($focused)
                .gateInput(minHeight: 64)
                .accessibilityLabel("Six-digit code")
                .accessibilityIdentifier("emailCodeField")
                .onChange(of: code) { _, value in
                    let digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    if code != digits { code = digits }
                }
            if let error { GateError(message: error) }
            Text("The code expires after 10 minutes.")
                .font(PalmyFont.caption)
                .foregroundStyle(PalmyTheme.fgMuted)
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let remaining = max(0, Int(ceil(resendAt.timeIntervalSince(timeline.date))))
                    Button(remaining > 0 ? String(localized: "Resend in \(remaining)s") : String(localized: "Resend code"),
                           action: resend)
                        .gateLink()
                        .foregroundStyle(remaining > 0 ? PalmyTheme.fgMuted : PalmyTheme.fg)
                        .disabled(remaining > 0 || resending || busy)
                        .accessibilityIdentifier("resendEmailCode")
                }
                Button("Change email") { dismiss() }
                    .gateLink()
                    .disabled(busy || resending)
            }
        }
        .task { focused = true }
        .navigationBarBackButtonHidden(busy || resending)
    }

    private func verify() {
        guard usable, !busy, !resending, code.count == 6 else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await env.verifyEmailCode(email: email, challenge: challenge, code: code) }
            catch {
                if case .server("code_expired") = error as? AppEnvironment.SignInError { usable = false }
                self.error = signInMessage(error)
            }
        }
    }

    private func resend() {
        guard !busy, !resending, resendAt <= .now else { return }
        resending = true
        error = nil
        Task {
            defer { resending = false }
            do {
                challenge = try await env.requestEmailCode(email: email)
                resendAt = .now.addingTimeInterval(Double(challenge.resendAfter))
                code = ""
                usable = true
                focused = true
            } catch {
                if case .rateLimited(let seconds) = error as? AppEnvironment.SignInError {
                    resendAt = .now.addingTimeInterval(Double(seconds ?? 60))
                }
                self.error = signInMessage(error)
            }
        }
    }
}

private struct PasswordStep: View {
    let env: AppEnvironment
    @State var email: String
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focus: Field?
    private enum Field { case email, password }

    init(env: AppEnvironment, email: String) {
        self.env = env
        _email = State(initialValue: email)
    }

    var body: some View {
        GateForm(title: "Sign in with password", submit: {
            GateSubmit(title: "Sign in", id: "emailSubmit", busy: busy,
                       enabled: email.contains("@") && !password.isEmpty, action: signIn)
        }) {
            TextField("Email", text: $email)
                .authEmailField()
                .focused($focus, equals: .email)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .gateInput()
                .focused($focus, equals: .password)
                .onSubmit(signIn)
            if let error { GateError(message: error) }
        }
        .task { focus = email.contains("@") ? .password : .email }
        .navigationBarBackButtonHidden(busy)
    }

    private func signIn() {
        guard !busy, email.contains("@"), !password.isEmpty else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await env.signInWithPassword(email: email, password: password) }
            catch { self.error = signInMessage(error) }
        }
    }
}

private struct GateForm<Submit: View, Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let submit: () -> Submit
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(PalmyFont.bvp(PalmyFont.BVP.bold, size: 32, relativeTo: .title))
                    .accessibilityAddTraits(.isHeader)
                content()
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            submit()
                .frame(maxWidth: 440)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(PalmyTheme.bg)
        }
        .font(PalmyFont.body)
        .foregroundStyle(PalmyTheme.fg)
        .background(PalmyTheme.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .tint(PalmyTheme.fg)
    }
}

private struct GateSubmit: View {
    let title: LocalizedStringKey
    let id: String
    let busy: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if busy { ProgressView().tint(PalmyTheme.onAccent) }
                Text(title).font(PalmyFont.body.weight(.semibold))
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(enabled || busy ? PalmyTheme.onAccent : PalmyTheme.fgMuted)
            .background(enabled || busy ? PalmyTheme.accent : PalmyTheme.surface,
                        in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.border, lineWidth: 1))
        }
        .buttonStyle(GatePress())
        .disabled(!enabled || busy)
        .accessibilityIdentifier(id)
    }
}

private struct GateError: View {
    let message: String

    var body: some View {
        Text(message)
            .font(PalmyFont.footnote)
            .foregroundStyle(PalmyTheme.danger)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}

private struct GatePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private extension View {
    func authEmailField() -> some View {
        textContentType(.emailAddress)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .gateInput()
    }

    func gateInput(minHeight: CGFloat = 52) -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: minHeight)
            .background(PalmyTheme.surface, in: RoundedRectangle(cornerRadius: PalmyTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: PalmyTheme.Radius.card)
                .strokeBorder(PalmyTheme.fgMuted, lineWidth: 1))
    }

    func gateLink() -> some View {
        font(PalmyFont.body.weight(.semibold))
            .frame(minHeight: 44)
            .buttonStyle(GatePress())
    }
}

private func signInMessage(_ error: Error) -> String {
    if let urlError = error as? URLError, urlError.code == .notConnectedToInternet || urlError.code == .networkConnectionLost {
        return String(localized: "No connection — try again when you're back online.")
    }
    return (error as? AppEnvironment.SignInError)?.errorDescription
        ?? String(localized: "Sign-in failed — try again.")
}
