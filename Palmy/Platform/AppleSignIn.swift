import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Sign in with Apple: ASAuthorizationAppleIDProvider with an SHA-256 nonce,
/// then the identity token is exchanged for a Palmy session on the Worker
/// (same shape as the Google flow). Requires the applesignin entitlement.
public enum AppleSignIn {
    enum Err: Error {
        case noIdentityToken, badAuthResponse, cancelled
    }

    /// Fresh nonce per attempt — Apple returns its SHA-256 in the JWT, the
    /// Worker checks the hash matches.
    static func rawNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Credential payload for the Worker — built from the system button's
    /// ASAuthorizationAppleIDCredential.
    public struct Credential {
        public let identityToken: String
        public let nonce: String
        /// Only present on the very first authorization.
        public let name: String?
    }

    static func credential(from cred: ASAuthorizationAppleIDCredential,
                           nonce: String) throws -> Credential {
        guard let data = cred.identityToken,
              let token = String(data: data, encoding: .utf8)
        else { throw Err.noIdentityToken }
        let parts = [cred.fullName?.givenName, cred.fullName?.familyName]
            .compactMap { $0 }.joined(separator: " ")
        return Credential(identityToken: token, nonce: nonce,
                          name: parts.isEmpty ? nil : parts)
    }

    /// Apple may revoke the credential (Settings › Sign in with Apple).
    /// Call on launch: `.revoked`/`notFound` → sign out.
    static func credentialState(userId: String) async -> ASAuthorizationAppleIDProvider.CredentialState {
        await withCheckedContinuation { cont in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userId) { state, _ in
                cont.resume(returning: state)
            }
        }
    }

    private struct AuthReply: Decodable {
        struct User: Decodable { let id: String; let email: String; let name: String? }
        let sessionToken: String
        let user: User
    }

    /// POST /v1/auth/apple — Worker verifies the JWT against Apple's JWKS.
    static func exchange(credential: Credential, proxyURL: URL,
                         clientKey: String?, deviceID: String,
                         timeZone: String) async throws -> (token: String, userId: String, email: String, name: String?) {
        var req = URLRequest(url: proxyURL.appendingPathComponent("/v1/auth/apple"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(timeZone, forHTTPHeaderField: "X-Time-Zone")
        if let key = clientKey, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Palmy-Key")
        }
        var body: [String: String] = [
            "identityToken": credential.identityToken,
            "nonce": credential.nonce,
            "deviceId": deviceID,
        ]
        if let name = credential.name { body["name"] = name }
        req.httpBody = try JSONEncoder().encode(body)
        let (data, res) = try await URLSession.shared.data(for: req)
        guard (res as? HTTPURLResponse)?.statusCode == 200,
              let auth = try? JSONDecoder().decode(AuthReply.self, from: data)
        else { throw Err.badAuthResponse }
        return (auth.sessionToken, auth.user.id, auth.user.email, auth.user.name)
    }

}
