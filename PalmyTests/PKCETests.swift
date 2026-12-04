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
