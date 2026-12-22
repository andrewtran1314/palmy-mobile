# App Review demo account

App Review requires a sign-in for gated apps. Palmy keeps a shared test
account on the production worker:

- **Email:** `test@palmy.dev`
- **Password:** held in `Config/LocalDebug.xcconfig` (`PALMY_TEST_PASSWORD`,
  gitignored, Debug-only) and `/tmp/palmy-test-account.txt` on the dev machine —
  never in the repo. Paste it into the App Review "demo account" fields.
- The account is a normal verified **Free** user (no special limits). In
  the review instructions, say to tap **Continue with email → Use an existing password**.
- `-PalmyTestLogin` auto-signs into it in **Debug builds only** (compiled
  out of Release; `Config/LocalDebug.xcconfig` is included only by the
  Debug configuration, so Release never sees `PALMY_TEST_*` — the build
  guard fails if they leak).

## Email sign-in rollout

Before releasing the app, verify a sending domain in Resend, configure
`RESEND_API_KEY` and `EMAIL_FROM` on the Worker, and apply `0007_email_codes.sql`
through the normal migration workflow. Apple private relay addresses may
also require registering the sender in Apple Developer. Do not send live
test mail to an address you do not own.

The Worker no longer accepts password signups or exposes an email lookup.
Customers with an existing password can still sign in with it. When an
unverified legacy account is claimed by proving control of the email, the
old password and sessions are revoked; the account ID and data stay put.
The already-verified App Review account keeps its password.

## Guideline 5.1.1(v) note
The account gate covers the whole app after onboarding — nothing in the
app is usable without an account. **Owner decision: the gate stays
mandatory for everyone, Free included** — Palmy's core features are
account-based sync, per-account AI quotas, and cross-device restore,
which is the App Review justification if 5.1.1(v) is raised.
