import { describe, it, expect, beforeEach } from "vitest";
import {
  clearJwksCache, seedJwks, verifyGoogleIdToken, AuthError,
} from "../src/googleAuth";
import {
  SESSION_RENEW_AFTER_MS, SESSION_TTL_MS, fileObjectKey, isSessionLive, newSessionToken,
  parseFilePath, renewedExpiry, sha256Hex,
} from "../src/userSync";

// Locally generated RSA key; the public half is injected as JWKS.
async function makeKey() {
  const pair = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256" },
    true, ["sign", "verify"]
  )) as CryptoKeyPair;
  const jwk = (await crypto.subtle.exportKey("jwk", pair.publicKey)) as JsonWebKey;
  return {
    pair: pair as unknown as { privateKey: CryptoKey; publicKey: CryptoKey },
    jwk: { ...jwk, kid: "test-kid" } as JsonWebKey & { kid: string },
  };
}

function b64url(input: string | Uint8Array): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function sign(
  key: CryptoKey, claims: Record<string, unknown>, kid = "test-kid"
): Promise<string> {
  const header = b64url(JSON.stringify({ alg: "RS256", kid }));
  const payload = b64url(JSON.stringify(claims));
  const sig = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${payload}`));
  return `${header}.${payload}.${b64url(new Uint8Array(sig))}`;
}

const AUD = "199447497137-0i4to12fb0rldm7mp7siladr6g3pn917.apps.googleusercontent.com";

function goodClaims(extra: Record<string, unknown> = {}) {
  return {
    iss: "https://accounts.google.com",
    aud: AUD,
    sub: "google-subject-1",
    email: "owner@example.com",
    email_verified: true,
    name: "Owner",
    exp: Math.floor(Date.now() / 1000) + 900,
    ...extra,
  };
}

describe("verifyGoogleIdToken", () => {
  beforeEach(() => clearJwksCache());

  it("accepts a correctly signed token", async () => {
    const { pair, jwk } = await makeKey();
    seedJwks([jwk]);
    const token = await sign(pair.privateKey, goodClaims());
    const claims = await verifyGoogleIdToken(token, [AUD]);
    expect(claims.sub).toBe("google-subject-1");
    expect(claims.email).toBe("owner@example.com");
  });

  it("rejects a wrong audience", async () => {
    const { pair, jwk } = await makeKey();
    seedJwks([jwk]);
    const token = await sign(pair.privateKey, goodClaims({ aud: "other-app" }));
    await expect(verifyGoogleIdToken(token, [AUD]))
      .rejects.toMatchObject({ code: "token_bad_aud" });
  });

  it("rejects an expired token", async () => {
    const { pair, jwk } = await makeKey();
    seedJwks([jwk]);
    const token = await sign(pair.privateKey,
      goodClaims({ exp: Math.floor(Date.now() / 1000) - 600 }));
    await expect(verifyGoogleIdToken(token, [AUD]))
      .rejects.toMatchObject({ code: "token_expired" });
  });

  it("rejects a bad signature", async () => {
    const { pair, jwk } = await makeKey();
    const other = await makeKey();
    seedJwks([jwk]);
    const token = await sign(other.pair.privateKey, goodClaims());
    await expect(verifyGoogleIdToken(token, [AUD]))
      .rejects.toMatchObject({ code: "token_bad_signature" });
  });

  it("rejects unverified email", async () => {
    const { pair, jwk } = await makeKey();
    seedJwks([jwk]);
    const token = await sign(pair.privateKey, goodClaims({ email_verified: false }));
    await expect(verifyGoogleIdToken(token, [AUD]))
      .rejects.toMatchObject({ code: "email_not_verified" });
  });
});

describe("sessions", () => {
  it("tokens are 32-byte base64url, hashed deterministically", async () => {
    const t = newSessionToken();
    expect(t).toMatch(/^[A-Za-z0-9_-]{43}$/);
    const h = await sha256Hex(t);
    expect(h).toMatch(/^[0-9a-f]{64}$/);
    expect(await sha256Hex(t)).toBe(h);
  });

  it("isSessionLive enforces expiry", () => {
    const exp = 1_000;
    expect(isSessionLive(exp, 999)).toBe(true);
    expect(isSessionLive(exp, 1_000)).toBe(false);
  });

  it("renewedExpiry extends to a full TTL at most once a day", () => {
    const now = 1_000_000_000;
    expect(renewedExpiry(now + 60_000, now)).toBe(now + SESSION_TTL_MS);
    expect(renewedExpiry(now + SESSION_TTL_MS - SESSION_RENEW_AFTER_MS - 1, now))
      .toBe(now + SESSION_TTL_MS);
    expect(renewedExpiry(now + SESSION_TTL_MS - SESSION_RENEW_AFTER_MS, now)).toBeNull();
    expect(renewedExpiry(now + SESSION_TTL_MS, now)).toBeNull();
  });
});

describe("file key isolation", () => {
  it("scopes every object under u/<userId>/", () => {
    expect(fileObjectKey("user1", "att9", false)).toBe("u/user1/att9");
    expect(fileObjectKey("user1", "att9", true)).toBe("u/user1/att9/thumb");
    expect(fileObjectKey("user2", "att9", false)).not.toBe(fileObjectKey("user1", "att9", false));
  });

  it("parses only the two allowed shapes", () => {
    expect(parseFilePath("/v1/files/abc")).toEqual({ attachmentId: "abc", thumb: false });
    expect(parseFilePath("/v1/files/abc/thumb")).toEqual({ attachmentId: "abc", thumb: true });
    expect(parseFilePath("/v1/files/a/b")).toBeNull();
    expect(parseFilePath("/v1/files")).toBeNull();
  });
});
