# App Review demo account

App Review requires a sign-in for gated apps. Palmy keeps a shared test
account on the production worker:

- **Email:** `test@palmy.dev`
- **Password:** held in `Config/Local.xcconfig` (`PALMY_TEST_PASSWORD`,
  gitignored) and `/tmp/palmy-test-account.txt` on the dev machine —
  never in the repo. Paste it into the App Review "demo account" fields.
- The account is a normal verified **Free** user (no special limits);
  it was created via `backend/scripts/create-test-account.sh`.
- `-PalmyTestLogin` auto-signs into it in **Debug builds only** (compiled
  out of Release; the Release build guard fails if `PALMY_TEST_*` values
  are non-empty).

## Guideline 5.1.1(v) note
The account gate covers the whole app after onboarding — nothing in the
app is usable without an account. Apple prefers some non-account
functionality to stay available; this is flagged for the owner to decide
whether any feature should sit outside the gate.
