# palmy-app

## Design rules

Before any UI work (web or mobile): apply the `ui-design-core`, `web-ui`, and `mobile-ui` skills in `.agents/skills/` (also linked under `.claude/skills/`), and read `DESIGN.md`. Copy is locked during restyles. <!-- design-kit:UI -->

## Verification workflow (keep it fast and light)

- One simulator only: iPhone 18 Pro `A1839EC7-8448-43A5-8AA1-B5D192C68B33`. Never boot/clone others; pass `-parallel-testing-enabled NO -disable-concurrent-destination-testing` to `xcodebuild test`.
- Build once (`build-for-testing`), then `test-without-building -only-testing:<Class>` for just the affected tests. Full UI suite only right before a TestFlight upload.
- Tiers: logic change → PalmyCore `swift test --filter` + backend `npx vitest run` + one app build. UI change → plus the one related UI test and 1–2 screenshots. No screen recordings unless explicitly asked.
- Artifacts (screenshots, frames, logs) go to `/tmp/palmy-artifacts/` and are deleted after review. In `docs/design/shots/` overwrite existing shots, don't add variants; revert shots that tests rewrite incidentally. Delete `.xcresult` bundles after reading them.
- Hand off small, related batches; urgent fixes ship on their own.

## Product definition

Palmy — iOS capture app (EN + VI). Surfaces: Home (today/recent), Library, Capture (dictate + photos + docs + ask), Notetaker (meeting recording), plus Settings/Account. Items = notes/documents with extracted fields, reminders, subscriptions (Renewals), meetings.

## Repo layout

- `Palmy/` — SwiftUI app. `Features/` per surface, `Platform/` infra (AppEnvironment, EmailLauncher…).
- `PalmyShare/` — share extension → drops payloads into App Group inbox, app ingests on launch (`PalmyApp.ingestInbox`).
- `PalmyActivity/` — Live Activity (meeting lock-screen controls: pause/mute/stop + Dynamic Island live line).
- `Packages/PalmyCore/` — models, GRDB repo, sync engine, AI providers, job queue.
- `Packages/WhisperRuntime/` — REMOVED (whisper.cpp xcframework). Local Whisper was dropped: heavy, slow, bad Vietnamese.
- `backend/` — Cloudflare Worker `palmy-proxy`: D1 `palmy-db`, R2 `palmy-files`, UsageCounter DO quotas. Deploy: `cd backend && npx wrangler deploy`.
- `web/` — static-export Next.js landing (EN `/`, VI `/vi/`). Deploy: `npm run build` → `npx wrangler pages deploy out --project-name palmy-web`.
- `project.yml` (xcodegen) → regenerate `Palmy.xcodeproj` after editing. xcode-select points to CLT — always call `/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild`.

## AI / STT provider matrix (decisions)

- **Meeting live stream (notetaker):** Soniox FIRST, Deepgram fallback — `sttCredential(providers: ["soniox","deepgram"])`. Soniox `language_hints_strict` can't flip into an unrelated language; Deepgram hints are bias-only. Streams: `SonioxMeetingStream`, `DeepgramMeetingStream` (nova-3, `language=multi`, diarize).
- **Capture/dictate mic:** Soniox first too (`streamProviders = ["soniox","deepgram"]` in SpeechTranscriber) — matches meeting quality; Soniox handles vi+en code-switching best.
- **Deferred batch STT:** `/v1/stt-async` (backend Deepgram async). NOT Soniox realtime.
- **No local Whisper anywhere.** Offline fallback = `MeetingBatchTranscriber`/`SFSpeechRecognizer` (apple) only.
- **Extract/summaries:** `/v1/extract` → DeepSeek (cloud default). On-device Apple Intelligence (`OnDeviceLLM`, iOS 26+) as degraded fallback when cloud fails — summary + ask answers get an "on-device" note; cloud job stays queued and rewrites when back online.
- **Polish:** `/v1/polish` — `engine:"deepseek"` for post-meeting batch (~3.5k-char chunks, 1 call/chunk); default engine = Gemini for live polish + stitch.

## Meeting pipeline semantics

- `transcription.pending` marker = **blocking**: summary waits, list/detail show "Transcribing…". Value format `"<attempts>:<deferReason>[@phase]"`, e.g. `1:finish@stt`. `hasTranscriptionPending` = marker *presence* (never compare `== "1"`).
- `transcription.gapfill` marker = **non-blocking**: live coverage ≥85% at save → extract runs immediately ("Polishing…"), transcriber backfills the tail in background then re-extracts.
- `DeferredTranscriber`: drains marked items newest-first; per-item watchdog 10 min → `watchdogTimeout` tag; `rateLimited` is TERMINAL (clears marker, extract proceeds on live text — never fall back to a worse engine on quota errors); `markPhase` writes `@take/@files/@stt/@merge` into the marker so stuck items are diagnosable via the synced `records` table.
- Meeting titles are FIXED `"Meeting · HH:mm"` — extract never overwrites meeting titles (`AIJobQueue` skips `.meeting` source). User rename writes `meeting.editedTitle` field.
- Live Activity `finish()` keeps the banner via `.after(8min)`; `MeetingActivity.dismissSaved` re-ends with `.immediate` when the user taps it.

## Backend quotas

Buckets: `ai` (extract/ask/parse), `polish`, `stt`, `voice`; per-device + global + anon-IP daily, reset UTC midnight. 429 → `ProviderError.rateLimited` with `retryAfter` — treat as terminal, propagate to `registerFailure`, never silently downgrade engine.

## UI/UX decisions

- Email draft sheet: revise = accent circle arrow inside the instruction field (visible with keyboard up); "Send via email…" → `EmailLauncher` action-sheet chooser (Mail in-app composer, Gmail, Outlook, Spark — detected via `canOpenURL`, share-sheet fallback). Mis-tap opens a cancellable dialog, not an app switch.
- Design tokens: `DESIGN.md` (Marigold Pocket, `--accent #f2a900`); `PalmyTheme`/`PalmyFont`/`PalmyIcon` in app.
- `Localizable.xcstrings` is 12k+ lines — insert translations with targeted edits (Python line insert), NEVER re-dump/format the whole JSON.

## Ship pipeline

- `./scripts/testflight.sh`: bumps `PALMY_BUILD_NUMBER` (YYMMDDHHmm) in `Config/Local.xcconfig` (gitignored) → xcodegen → archive → `exportArchive` upload. Signing is **automatic** — named "Palmy AppStore" profiles lack the current cert; Team Store profiles are Xcode-managed and can't be used with manual signing. Don't reintroduce manual `provisioningProfiles`.
- Test hooks: `-PalmyTestLogin`, `-PalmyAudioFile`, `-PalmyDemoData`, `-PalmyFakeTranscript`, `-PalmySonioxKey`, `-PalmyMeetingsOffline` (forces meeting defer for deferred-path UI tests).

## Language / locale

- **In-app language** = `AppPrefs.appLanguage` ("system"|"en"|"vi") → `applyAppLanguage()` writes `AppleLanguages` in `PalmyApp.init`. Settings › Language picker shows an inline "applies next launch" hint.
- **Live switching is NOT possible** — verified empirically: `String(localized:)` honors a Bundle-method swizzle but SwiftUI `Text(LocalizedStringKey)` resolves through `CFBundleCopyLocalizedString` (C API, unswizzlable, cached). Don't retry; restart-to-apply is the design.
- Tests that need EN must pin `-palmy.appLanguage system` in launch args (argument domain), else a stored vi pref from an earlier run leaks into the next launch.
- `AppPrefs.interfaceLanguage` returns the override (used by dictation/meeting speech fallbacks).

## Backend data + sync reset

- Rate limits: daily per-device `LIMITS` + `GLOBAL_LIMITS` in `backend/src/rateLimit.ts` apply to **free/anon only** — Pro skips daily buckets entirely (`isPro` check in `src/index.ts`); Pro ceiling is weekly `PLAN_LIMITS` in `usage.ts` (20k AI/wk). `Retry-After` = seconds to UTC midnight.
- **Wipe a test user's cloud data (keep Pro):** delete their `records`, `files`, `usage` rows in D1 (`user_id` / `subject='user:<id>'`), delete their R2 objects in `palmy-files`, then force a client resync — hard-deleted rows leave no tombstones so clients won't drop orphans on their own:
  ```sql
  INSERT INTO user_sync_state (user_id, purged_before_seq) VALUES (?, 500000) ON CONFLICT ... MAX();
  INSERT INTO records (user_id, tbl, id, updated_at, deleted_at, data, server_seq)
    VALUES (?, 'item', '<uuid>', ?, ?, NULL, 500000);  -- sentinel anchors seq allocator
  ```
  The sentinel keeps future server_seq > purged_before_seq (else clients resync forever). Next pull → `{resync:true}` → client drops synced-clean orphans + re-pulls empty. plans/sessions/identities untouched → Pro survives.
