/// Apple identity-token verification with WebCrypto — no library.
/// JWKS from https://appleid.apple.com/auth/keys, cached per Cache-Control.

import { AuthError } from "./googleAuth";

export interface AppleClaims {
  sub: string;
  email?: string;
  email_verified?: boolean | string;
  aud: string;
  iss: string;
  exp: number;
  nonce?: string;
}

const JWKS_URL = "https://appleid.apple.com/auth/keys";
/// Sign in with Apple tokens are minted for the app's bundle id.
export const APPLE_AUD = "com.andrewtran.palmy";

interface Jwk extends JsonWebKey { kid?: string }

let jwksCache: { keys: Jwk[]; expiresAt: number } | null = null;

export async function fetchAppleJwks(
  fetchFn: typeof fetch = fetch,
  jwksUrl: string = JWKS_URL
): Promise<Jwk[]> {
  const now = Date.now();
  if (jwksCache && jwksCache.expiresAt > now) return jwksCache.keys;
  const res = await fetchFn(jwksUrl);
  if (!res.ok) throw new AuthError("jwks_unavailable");
  const maxAge = /max-age=(\d+)/.exec(res.headers.get("cache-control") ?? "");
  const ttl = maxAge ? Math.min(Number(maxAge[1]), 86400) * 1000 : 3600_000;
  const body = (await res.json()) as { keys: Jwk[] };
  jwksCache = { keys: body.keys ?? [], expiresAt: now + ttl };
  return jwksCache.keys;
}

export function seedAppleJwks(keys: Jwk[], ttlMs = 3600_000): void {
  jwksCache = { keys, expiresAt: Date.now() + ttlMs };
}

export function clearAppleJwksCache(): void {
  jwksCache = null;
}

function b64urlToBytes(s: string): Uint8Array {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/");
  const padded = b64 + "=".repeat((4 - (b64.length % 4)) % 4);
  const bin = atob(padded);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function sha256Hex(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/// Verifies an Apple identity token: RS256 against Apple's JWKS,
/// iss = https://appleid.apple.com, aud = the app bundle id, exp (60 s skew)
/// and the nonce claim (SHA-256 of the raw nonce sent to Apple).
export async function verifyAppleIdToken(
  idToken: string,
  rawNonce: string,
  opts: { fetch?: typeof fetch; jwksUrl?: string; now?: number; aud?: string } = {}
): Promise<AppleClaims> {
  const parts = idToken.split(".");
  if (parts.length !== 3) throw new AuthError("token_malformed");
  let header: { alg?: string; kid?: string };
  let claims: AppleClaims;
  try {
    header = JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[0])));
    claims = JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[1])));
  } catch {
    throw new AuthError("token_malformed");
  }
  if (header.alg !== "RS256" || !header.kid) throw new AuthError("token_bad_header");

  const keys = await fetchAppleJwks(opts.fetch, opts.jwksUrl);
  const jwk = keys.find((k) => k.kid === header.kid && k.kty === "RSA");
  if (!jwk) throw new AuthError("token_unknown_key");

  const key = await crypto.subtle.importKey(
    "jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]
  );
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5", key,
    b64urlToBytes(parts[2]) as BufferSource,
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`)
  );
  if (!ok) throw new AuthError("token_bad_signature");

  const now = opts.now ?? Date.now();
  if (claims.iss !== "https://appleid.apple.com") throw new AuthError("token_bad_iss");
  if (claims.aud !== (opts.aud ?? APPLE_AUD)) throw new AuthError("token_bad_aud");
  if (!claims.exp || claims.exp * 1000 < now - 60_000) throw new AuthError("token_expired");
  if (!rawNonce || claims.nonce !== await sha256Hex(rawNonce)) {
    throw new AuthError("token_bad_nonce");
  }
  return claims;
}
