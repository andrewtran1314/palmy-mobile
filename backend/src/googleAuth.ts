/// Google ID-token verification with WebCrypto — no library.
/// JWKS is fetched from Google and cached per its Cache-Control max-age.

export interface GoogleClaims {
  sub: string;
  email?: string;
  email_verified?: boolean;
  name?: string;
  aud: string;
  iss: string;
  exp: number;
}

export class AuthError extends Error {
  code: string;
  constructor(code: string) {
    super(code);
    this.code = code;
  }
}

const JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs";

interface GoogleJwk extends JsonWebKey {
  kid?: string;
}

interface Jwks {
  keys: GoogleJwk[];
}

// Module-level cache shared across requests in the same isolate.
let jwksCache: { keys: GoogleJwk[]; expiresAt: number } | null = null;

/// Injectable for tests — pass a fetch that returns a local JWKS.
export async function fetchJwks(
  fetchFn: typeof fetch = fetch,
  jwksUrl: string = JWKS_URL
): Promise<GoogleJwk[]> {
  const now = Date.now();
  if (jwksCache && jwksCache.expiresAt > now) return jwksCache.keys;
  const res = await fetchFn(jwksUrl);
  if (!res.ok) throw new AuthError("jwks_unavailable");
  const maxAge = /max-age=(\d+)/.exec(res.headers.get("cache-control") ?? "");
  const ttl = maxAge ? Math.min(Number(maxAge[1]), 86400) * 1000 : 3600_000;
  const body = (await res.json()) as Jwks;
  jwksCache = { keys: body.keys ?? [], expiresAt: now + ttl };
  return jwksCache.keys;
}

/// Test hook: inject keys directly instead of fetching.
export function seedJwks(keys: GoogleJwk[], ttlMs = 3600_000): void {
  jwksCache = { keys, expiresAt: Date.now() + ttlMs };
}

export function clearJwksCache(): void {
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

/// Verifies a Google ID token: RS256 signature against JWKS, iss, aud, exp
/// (60 s skew) and email_verified. Returns the claims or throws AuthError.
export async function verifyGoogleIdToken(
  idToken: string,
  allowedAuds: string[],
  opts: { fetch?: typeof fetch; jwksUrl?: string; now?: number } = {}
): Promise<GoogleClaims> {
  const parts = idToken.split(".");
  if (parts.length !== 3) throw new AuthError("token_malformed");
  let header: { alg?: string; kid?: string };
  let claims: GoogleClaims;
  try {
    header = JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[0])));
    claims = JSON.parse(new TextDecoder().decode(b64urlToBytes(parts[1])));
  } catch {
    throw new AuthError("token_malformed");
  }
  if (header.alg !== "RS256" || !header.kid) throw new AuthError("token_bad_header");

  const keys = await fetchJwks(opts.fetch, opts.jwksUrl);
  const jwk = keys.find((k) => k.kid === header.kid && k.kty === "RSA");
  if (!jwk) throw new AuthError("token_unknown_key");

  const key = await crypto.subtle.importKey(
    "jwk",
    jwk,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"]
  );
  const ok = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    key,
    b64urlToBytes(parts[2]) as BufferSource,
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`)
  );
  if (!ok) throw new AuthError("token_bad_signature");

  const now = opts.now ?? Date.now();
  if (claims.iss !== "accounts.google.com" && claims.iss !== "https://accounts.google.com") {
    throw new AuthError("token_bad_iss");
  }
  if (!allowedAuds.includes(claims.aud)) throw new AuthError("token_bad_aud");
  if (!claims.exp || claims.exp * 1000 < now - 60_000) throw new AuthError("token_expired");
  if (claims.email_verified !== true) throw new AuthError("email_not_verified");
  return claims;
}
