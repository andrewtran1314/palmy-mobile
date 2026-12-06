import XCTest
import CryptoKit
@testable import Palmy

final class PKCETests: XCTestCase {
    func testChallengeIsBase64URLSHA256OfVerifier() {
        // RFC 7636 appendix B worked example.
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(GoogleSignIn.PKCE.challenge(verifier),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testVerifierIsBase64URLAndHighEntropy() {
        let v = GoogleSignIn.PKCE.verifier()
        XCTAssertGreaterThanOrEqual(v.count, 43)
        XCTAssertNil(v.range(of: "[^A-Za-z0-9_-]", options: .regularExpression))
        XCTAssertNotEqual(v, GoogleSignIn.PKCE.verifier())
    }
}

/// The auth URL must never force re-consent (each fresh grant emails the
/// user) or ask for offline access — we only need the id_token.
final class GoogleAuthURLTests: XCTestCase {
    func testAuthURLParams() {
        let url = GoogleSignIn.authURL(clientID: "cid.apps.googleusercontent.com",
                                     redirectURI: "r:/cb", state: "s",
                                     verifier: "v")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems ?? []
        func q(_ n: String) -> String? {
            items.first(where: { $0.name == n })?.value
        }
        XCTAssertEqual(q("prompt"), "select_account")
        XCTAssertEqual(q("scope"), "openid email profile")
        XCTAssertEqual(q("response_type"), "code")
        XCTAssertEqual(q("client_id"), "cid.apps.googleusercontent.com")
        XCTAssertNil(q("access_type"))
        XCTAssertNotNil(q("code_challenge"))
        XCTAssertEqual(q("code_challenge_method"), "S256")
        XCTAssertEqual(q("state"), "s")
        // The bare string "consent" must not appear as the prompt value.
        XCTAssertNotEqual(q("prompt"), "consent")
    }
}
