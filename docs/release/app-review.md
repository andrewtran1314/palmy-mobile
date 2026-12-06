# App Review demo account

App Review requires a sign-in for gated apps. Palmy keeps a shared test
account on the production worker:

- **Email:** `test@palmy.dev`
- **Password:** held in `Config/LocalDebug.xcconfig` (`PALMY_TEST_PASSWORD`,
  gitignored, Debug-only) and `/tmp/palmy-test-account.txt` on the dev machine —
  never in the repo. Paste it into the App Review "demo account" fields.
- The account is a normal verified **Free** user (no special limits);
  it was created via `backend/scripts/create-test-account.sh`.
- `-PalmyTestLogin` auto-signs into it in **Debug builds only** (compiled
  out of Release; `Config/LocalDebug.xcconfig` is included only by the
  Debug configuration, so Release never sees `PALMY_TEST_*` — the build
  guard fails if they leak).

## Guideline 5.1.1(v) note
The account gate covers the whole app after onboarding — nothing in the
app is usable without an account. **Owner decision: the gate stays
mandatory for everyone, Free included** — Palmy's core features are
account-based sync, per-account AI quotas, and cross-device restore,
which is the App Review justification if 5.1.1(v) is raised.
