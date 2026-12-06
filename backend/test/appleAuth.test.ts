import { describe, it, expect, beforeEach } from "vitest";
import {
  APPLE_AUD, clearAppleJwksCache, seedAppleJwks, verifyAppleIdToken,
} from "../src/appleAuth";
import { AuthError } from "../src/googleAuth";

async function makeKey() {
  const pair = (await crypto.subtle.generateKey(
    { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256" },
    true, ["sign", "verify"]
  )) as CryptoKeyPair;
  const jwk = (await crypto.subtle.exportKey("jwk", pair.publicKey)) as JsonWebKey;
  return { pair, jwk: { ...jwk, kid: "apple-kid" } as JsonWebKey & { kid: string } };
}

function b64url(input: string | Uint8Array): string {
  const bytes = typeof input === "string" ? new TextEncoder().encode(input) : input;
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function sign(key: CryptoKey, claims: Record<string, unknown>): Promise<string> {
  const header = b64url(JSON.stringify({ alg: "RS256", kid: "apple-kid" }));
  const payload = b64url(JSON.stringify(claims));
  const sig = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${payload}`));
  return `${header}.${payload}.${b64url(new Uint8Array(sig))}`;
}

async function nonceHash(raw: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

const RAW_NONCE = "raw-nonce-123";

async function goodClaims() {
  return {
    iss: "https://appleid.apple.com",
    aud: APPLE_AUD,
    sub: "apple-subject-1",
    email: "relay@privaterelay.appleid.com",
    exp: Math.floor(Date.now() / 1000) + 600,
    nonce: await nonceHash(RAW_NONCE),
  };
}

describe("verifyAppleIdToken", () => {
  beforeEach(() => clearAppleJwksCache());

  it("accepts a correctly signed token with nonce", async () => {
    const { pair, jwk } = await makeKey();
    seedAppleJwks([jwk]);
    const claims = await verifyAppleIdToken(
      await sign(pair.privateKey, await goodClaims()), RAW_NONCE);
    expect(claims.sub).toBe("apple-subject-1");
    expect(claims.email).toContain("appleid.com");
  });

  it("rejects a wrong nonce", async () => {
    const { pair, jwk } = await makeKey();
    seedAppleJwks([jwk]);
    await expect(verifyAppleIdToken(
      await sign(pair.privateKey, await goodClaims()), "other-nonce"))
      .rejects.toThrow(new AuthError("token_bad_nonce"));
  });

  it("rejects a wrong audience", async () => {
    const { pair, jwk } = await makeKey();
    seedAppleJwks([jwk]);
    const claims = { ...(await goodClaims()), aud: "com.other.app" };
    await expect(verifyAppleIdToken(await sign(pair.privateKey, claims), RAW_NONCE))
      .rejects.toThrow(new AuthError("token_bad_aud"));
  });

  it("rejects an expired token", async () => {
    const { pair, jwk } = await makeKey();
    seedAppleJwks([jwk]);
    const claims = { ...(await goodClaims()), exp: Math.floor(Date.now() / 1000) - 600 };
    await expect(verifyAppleIdToken(await sign(pair.privateKey, claims), RAW_NONCE))
      .rejects.toThrow(new AuthError("token_expired"));
  });

  it("rejects a bad signature", async () => {
    const { pair, jwk } = await makeKey();
    const other = await makeKey();
    seedAppleJwks([jwk]);
    await expect(verifyAppleIdToken(
      await sign(other.pair.privateKey, await goodClaims()), RAW_NONCE))
      .rejects.toThrow();
  });
});
