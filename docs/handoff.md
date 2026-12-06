# Handoff — account-switch fix + remaining queue

State as of `main @ d213f1a`. WIP lives on branch `wip/account-stores`
(commit `1c7b539`). Continue from there.

## Account-switch fix (privacy-critical, owner-reported)

**Bug:** after sign-out + sign-in with a NEW account, the app showed the
previous account's items, and the sync engine likely pushed the old rows
into the new account's cloud.

**Design (lead-approved):**
- Per-account stores: `accounts/<userId>/` under the App Group base —
  `Palmy.sqlite`, `files/`, `pending-audio/`, all per store. Sign-in opens
  that user's store (created empty → pull fills it). Sign-out closes it.
  Data stays on device but is never shown/synced for another user.
- Store dir records its owner in an `owner` marker file.
- Legacy single store migrates once into `accounts/_unclaimed/` (or
  `accounts/<ownerId>/` if an owner is recorded). The FIRST account to
  sign in claims `_unclaimed` (only when no other account dirs exist);
  otherwise it stays inert and Settings offers "Import items from before
  you signed in".
- Sync push refuses when store owner ≠ session user
  (`SyncError.storeOwnerMismatch`).
- Sign-out (menu or 401 `session_invalid` or Apple revocation): stop+save
  any active recording to the old store first, close drawer, pop nav,
  dismiss sheets, close store → reactive `AccountGateView` full-screen over
  an empty shell. Sign-in resets to Home tab root (override
  `@SceneStorage("palmy.tab")`), pops pushed screens, clears deep links.
- Remove the drawer's signed-out "Continue with Google" branch (gate is
  mandatory).
- UI test: sign in (test account) → sign out → gate, no items → re-sign-in
  → data back, Home selected, no back button.

### Done (on `wip/account-stores`)
- `Packages/PalmyCore/Sources/PalmyCore/AccountStore.swift` (new):
  `storeDir`, `owner`/`stampOwner`, `hasStore`, `accountIds`,
  `unclaimedHasData`, `migrateLegacy(base:ownerId:)` (moves root
  `Palmy.sqlite*`/`files/`/`pending-audio/`/`framegap.log` into
  `accounts/<id>`), `claimUnclaimed(base:userId:)`, and
  `AccountStore.current` (active store dir — read by pending-audio).
- `SyncEngine`: `ownerId` + `sessionUserId` init params; `sync()` throws
  `storeOwnerMismatch` when both known and different.
- `PendingAudio.swift`: `pendingDirectory` now under `AccountStore.current`
  instead of the App Group root.

### Remaining on that branch
- `AppEnvironment`: `rebindStore(accountId:)` (rebuild db/repo/filesDir/
  capture/queue/notifications/semanticSearch, clear usage/vector caches,
  bump `storeGeneration`), store selection in init
  (`palmy.activeStore` defaults, `AccountStore.migrateLegacy` with
  `palmy.lastUserId`), `activateStore(for userId)` on `acceptSession` and
  the `startCloud` `/v1/me` restore (claim `_unclaimed` on first sign-in),
  `signOutLocally` → recording stop hook + rebind to `_unclaimed` +
  notification reschedule, `deleteAccount` wipes that user's folder,
  `makeEngine` passes `ownerId:`/`sessionUserId:`.
- `RootView`: `.task(id: env.storeGeneration)` + VM reset on change;
  `onChange(cloudUser)` → drawer closed, sheets dismissed, Home tab root;
  `env.prepareSignOut` hook → `meetingSession.finish()` (check the real
  stop/save API — `MeetingSession.finishAsync` exists).
- `DrawerView`: remove signed-out "Continue with Google" else-branch
  (~lines 110–145).
- `SettingsView`: "Import items from before you signed in" row when
  `AccountStore.unclaimedHasData(base:)` — merge unclaimed rows into the
  active store (needs an import helper; reuse item/field/attachment copy).
- Tests: PalmyCore `AccountStoreTests` (migration owner paths, claim
  rules, push-guard refusal — spy `SyncTransport`), UI test per spec.
- **D1 audit + cleanup SQL (report only, NO deletes):** find records whose
  `(tbl,id)` exist under >1 `user_id` pushed from the same `device_id`:
  ```sql
  SELECT tbl, id, device_id, COUNT(DISTINCT user_id) AS users
  FROM records GROUP BY tbl, id, device_id
  HAVING COUNT(DISTINCT user_id) > 1;
  -- per affected user:
  SELECT user_id, COUNT(*) FROM records
  WHERE (tbl, id) IN (SELECT tbl, id FROM records
    GROUP BY tbl, id HAVING COUNT(DISTINCT user_id) > 1)
  GROUP BY user_id;
  -- proposed cleanup (needs lead+owner confirm):
  -- delete rows belonging to the *non-owner* user for each duplicated id
  -- (owner = user whose store's updated_at is earliest / first push).
  ```
  Run via `wrangler d1 execute --remote <db> --command "…"`.

## Remaining queue (in order)
1. **Meeting Q&A group** (`feat: ask about this meeting`):
   - Notetaker tab: remove big bottom "New meeting" → "+" header button
     top-right (44pt, a11y "New meeting"); keep empty-state text link.
   - Cross-meeting ask bar on Notetaker ("Ask about your meetings…" + mic):
     on-device retrieval (embed via `/v1/embed` query, vector-index score
     transcript windows filtered to meeting items, top ~10, keyword
     fallback) → `POST /v1/meetings/ask` or reuse `/v1/meeting/ask` with
     citations `{meetingId, start, quote}` rendered "Q1 budget review ·
     [03:12]"; tap → meeting detail scrolled to utterance. No persisted
     history; question's language; 1 AI use; off-topic; "Save to notes"
     into most-cited meeting.
   - Per-meeting composer in meeting detail: bottom-anchored
     "Ask about this meeting…" + mic; 3–5 suggestion chips generated ONCE
     with the default summary (hidden field `ask.suggestions`); half-height
     sheet (draggable), streamed answers, `[03:12]` citations that
     dismiss-to-medium + expand transcript + scroll+highlight; buttons:
     Copy/Share/Remind me/Send as email; follow-up chips; states
     thinking/off-topic/402/offline. Answers not persisted; "Save to
     notes" appends Q&A as "Saved answers" (hidden field, NoteFormatter).
   - Backend `POST /v1/meeting/ask {question, context:[{start,text}],
     history:[≤4 turns], language, uiLocale}` → `{answer, citations,
     followups, actionItems?, email?, offTopic?}`; only-answer-from-context,
     500-char question cap, 12k context cap, 1 AI use (0.5 off-topic);
     vitest schema/caps/off-topic.
   - **Stuck "Palmy is reading this…" bug:** two meetings stuck — check
     summarize job failure/quota/empty transcript/killed app/undrained
     pending-audio. Stuck jobs retry or settle "Couldn't summarize —
     Retry"; empty transcript settles "No speech recorded" with no AI call.
   - Screenshots: header "+", ask bar + cited answer, per-meeting
     composer+chips, fixed meeting states.
2. **`feat: re-upload expired files on upgrade`** (briefed earlier):
   on Pro transition re-upload `expired`/missing attachments whose local
   file exists via `POST /v1/files/status`; server clears `expired`,
   `expires_at=NULL` for Pro; Free re-upload gets fresh 7-day. vitest +
   PalmyCore tests.
3. **`feat: offline meetings with deferred transcription`** (large):
   m4a capture, BGProcessingTask, worker `stt/async`, Apple fallback —
   shares `PendingAudioWriter`/`MeetingBatchTranscriber` plumbing from
   `f030302`.
4. `scripts/testflight.sh` at the end (lead runs it).

## Operational facts
- **TestFlight:** build from a CLEAN worktree at HEAD —
  `git worktree add /tmp/palmy-tf HEAD`, run `scripts/testflight.sh`
  there (Release guard rejects `PALMY_TEST_*`; Debug creds live only in
  `Config/LocalDebug.xcconfig` — gitignored, Debug-only).
- **xcconfigs:** `Config/Debug.xcconfig`/`Release.xcconfig` wrap Base+Local;
  only Debug includes `LocalDebug.xcconfig` (`PALMY_REVENUECAT_KEY_DEBUG`,
  `PALMY_TEST_EMAIL`, `PALMY_TEST_PASSWORD`). Test account
  `test@palmy.dev` exists on prod; creds in `Config/LocalDebug.xcconfig`
  and `/tmp/palmy-test-account.txt`.
- **Worker:** `backend/`, deploy `wrangler deploy`, tail
  `wrangler tail --format json > /tmp/wrangler-tail.jsonl`. New endpoints:
  add to route handler AND the bucket whitelist (~line 128 index.ts).
- **Env:** xcodegen after adding files; iPhone 18 Pro sim
  `7A386E95-F065-4025-B5E4-730E8CA18669`; bundle `com.andrewtran.palmy`;
  App Group `group.com.andrewtran.palmy`. DEBUG flags: `-PalmyTestLogin`,
  `-PalmyTestSession`, `-PalmyNoAuthGate`, `-PalmyTempStore`,
  `-PalmyMinimizeCycles`, `-PalmyDictate`.
- **Entitlements:** `Palmy.entitlements` is xcodegen-generated —
  `com.apple.developer.applesignin` declared via `project.yml`
  `entitlements.properties` (added in `b31502e`); verify archives with
  `codesign -d --entitlements`.
- **xcstrings:** edit carefully — a script edit garbled it once; vi
  plural variants live under `variations.plural` (catalog test is green
  since `377eda2`).
- **Account gate is mandatory for everyone** incl. Free (owner decision —
  accurate user counts; justification documented in
  `docs/release/app-review.md`).
