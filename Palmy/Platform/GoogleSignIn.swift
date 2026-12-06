import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Google OAuth via ASWebAuthenticationSession — authorization code flow with
/// PKCE S256, no SDK. Returns an id_token that is exchanged for a Palmy
/// session on the Worker.
enum GoogleSignIn {
    struct SignInResult {
        let sessionToken: String
        let userId: String
        let email: String
        let name: String?
    }

    enum PKCE {
        static func verifier() -> String {
            var bytes = [UInt8](repeating: 0, count: 64)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            return base64url(Data(bytes))
        }

        static func challenge(_ verifier: String) -> String {
            base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        }

        private static func base64url(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    enum Err: Error {
        case missingClientID, noCallback, badState, noCode, exchangeFailed(Int), badAuthResponse
        case cancelled
    }

    private static let authBase = "https://accounts.google.com/o/oauth2/v2/auth"
    private static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!

    static func signIn(clientID: String, proxyURL: URL, clientKey: String?,
                       deviceID: String) async throws -> SignInResult {
        guard !clientID.isEmpty else { throw Err.missingClientID }
        let reversed = "com.googleusercontent.apps." +
            String(clientID.split(separator: ".")[0])
        let redirectURI = "\(reversed):/oauth2redirect"

        let verifier = PKCE.verifier()
        let state = UUID().uuidString
        let url = Self.authURL(clientID: clientID, redirectURI: redirectURI,
                               state: state, verifier: verifier)

        let callback = try await webSession(url: url, scheme: reversed)
        guard let c = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              c.queryItems?.first(where: { $0.name == "state" })?.value == state
        else { throw Err.badState }
        guard let code = c.queryItems?.first(where: { $0.name == "code" })?.value
        else { throw Err.noCode }

        var form = URLComponents()
        form.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "code", value: code),
            .init(name: "code_verifier", value: verifier),
            .init(name: "grant_type", value: "authorization_code"),
            .init(name: "redirect_uri", value: redirectURI),
        ]
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(form.percentEncodedQuery!.utf8)
        let (tData, tRes) = try await URLSession.shared.data(for: req)
        guard let http = tRes as? HTTPURLResponse, http.statusCode == 200 else {
            throw Err.exchangeFailed((tRes as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard let obj = try JSONSerialization.jsonObject(with: tData) as? [String: Any],
              let idTok = obj["id_token"] as? String
        else { throw Err.badAuthResponse }

        // Exchange the id_token for a Palmy session on the Worker.
        var areq = URLRequest(url: proxyURL.appendingPathComponent("/v1/auth/google"))
        areq.httpMethod = "POST"
        areq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        areq.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let key = clientKey, !key.isEmpty {
            areq.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        areq.httpBody = try JSONEncoder().encode([
            "idToken": idTok, "deviceId": deviceID,
        ])
        let (aData, aRes) = try await URLSession.shared.data(for: areq)
        guard (aRes as? HTTPURLResponse)?.statusCode == 200,
              let auth = try? JSONDecoder().decode(AuthReply.self, from: aData)
        else { throw Err.badAuthResponse }
        return SignInResult(sessionToken: auth.sessionToken,
                            userId: auth.user.id, email: auth.user.email,
                            name: auth.user.name)
    }

    /// The OAuth authorization URL. `prompt=select_account` keeps the
    /// account chooser without forcing re-consent — a fresh consent grant
    /// (and the "you gave Palmy access" security email) is what Google
    /// sends when consent is re-shown, so we never request `consent` or
    /// `access_type=offline`.
    static func authURL(clientID: String, redirectURI: String,
                        state: String, verifier: String) -> URL {
        var comps = URLComponents(string: authBase)!
        comps.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "openid email profile"),
            .init(name: "state", value: state),
            .init(name: "prompt", value: "select_account"),
            .init(name: "code_challenge", value: PKCE.challenge(verifier)),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        return comps.url!
    }

    private struct AuthReply: Decodable {
        struct User: Decodable { let id: String; let email: String; let name: String? }
        let sessionToken: String
        let user: User
    }

    @MainActor
    private static func webSession(url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let session = ASWebAuthenticationSession(
                url: url, callbackURLScheme: scheme
            ) { url, error in
                if let error = error as? ASWebAuthenticationSessionError,
                   error.code == .canceledLogin {
                    cont.resume(throwing: Err.cancelled)
                } else if let url {
                    cont.resume(returning: url)
                } else {
                    cont.resume(throwing: error ?? Err.noCallback)
                }
            }
            session.presentationContextProvider = AnchorProvider.shared
            session.prefersEphemeralWebBrowserSession = false
            session.start()
        }
    }
}

final class AnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = AnchorProvider()
    func presentationAnchor(for _: ASWebAuthenticationSession) -> ASPresentationAnchor {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first,
              let win = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
        else { return ASPresentationAnchor() }
        return win
    }
}
