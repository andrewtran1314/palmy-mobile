# Final audit — Palmy MVP

Date: 2026-12-04 · Head: post-`fix(app): final audit fixes` · All suites green.

## Step 1 — Test suite results

| Suite | Command | Result |
|---|---|---|
| PalmyCore | `swift test --package-path Packages/PalmyCore` | **40 tests, 0 failures** |
| Backend (Worker) | `npm --prefix backend test` | **14 tests, 6 files, all passed** |
| App unit | `xcodebuild test` (iPhone 17 Pro, iOS 26.5) | **28 tests, 0 failures** |
| App UI | same run | **8 tests, 0 failures** — **TEST SUCCEEDED** |

UI suites: AuditUITests (4 — screens, onboarding+keyboard, Dynamic Type xxxLarge, notification scheduling), CaptureUITests (1), LocalizationUITests (1), OnboardingUITests (1), ShareUITests (1).

## Step 2 — Review Focus coverage

| # | Scenario | Covering tests | Status |
|---|---|---|---|
| 1 | Blurry/empty image, empty OCR → `needs_review`, keep image, no AI call | `CaptureTests.testEmptyOCRGivesNeedsReviewAndNoJob`, `ExtractionTests.testNoFieldsOnDocumentKindNeedsReview` | PASS |
| 2 | Vietnamese dates (`05/12/2026`, `ngày 5 tháng 12`) read dd/mm, ambiguous → lower confidence | `ExtractionTests.testVietnameseDates`, `testUSLocaleAmbiguousDates`, `testDueDateFarInThePastNeedsReview`, `TodayTests.testDateOnlyWeekdayIsCorrectAcrossTimeZonesAndLocales` | PASS |
| 3 | Money formats (`1.250.000đ`, `1,250,000 VND`, `1250.50`) | `ExtractionTests.testMoneyFormats`, `testUnparseableAmountLowersConfidence` | PASS |
| 4 | Past reminders not scheduled; 64-notification cap keeps nearest; flight tz kept | `ReminderTests.testPastFireDateIsNotScheduled`, `testPlanKeepsNearest64AndCancelsRest`, `testPlanFillsFreedSlotsWhenOneFires`, `testFlightSuggestsThreeHoursBeforeInFlightTimeZone`, `testOverdueListsUnhandledPastReminders` | PASS |
| 5 | Same-hash capture → no second AI call, marked duplicate | `CaptureTests.testSameHashSkipsSecondAICall` | PASS |
| 6 | Proxy slow/error/offline → item saved, `rawText` searchable, job retries | `QueueTests.testOfflineErrorKeepsItemSearchableByRawText`, `testRetriesThreeTimesWithBackoffThenFails`, `testDailyCapDefersJobToNextDay`, `ProvidersTests.testRouterReturnsOnDeviceWhenCloudThrows`, `testProxyMapsHTTP429ToRateLimited`, `AskRemindersTests.testOfflineSearchFallsBackToKeywords` | PASS |

## Step 3 — mobile-ui "Done" checklist

Screenshots: `docs/design/shots/final/` — `large/` (iPhone 17 Pro Max, 23 shots), `small/` (iPhone 17e, 23 shots), `17pro/` (reference set). Light + dark for Today, Item, Ask, Reminders, Notes, Settings and all 3 onboarding steps; keyboard shots for Ask composer and Type sheet; xxxLarge Dynamic Type on Today/Item/Ask.

| Check | Result |
|---|---|
| Safe area (notch, home indicator, dock 12pt above indicator) | PASS — verified across the full screenshot set on both devices, no clipping |
| Keyboard walk | PASS — `ask-keyboard-light.png`, `type-keyboard-light.png`: composer/editor stay visible, inputs not hidden |
| Touch targets ≥44 | PASS after fix — found and fixed: Today ask bar 40→44; Palmy-says chips, Ask suggestion chips, "See all", item peek Yes/Pick-a-time, Reminders action chips all had 36pt labels → 44pt hit area via transparent padding + `contentShape` (visuals unchanged). Remaining sub-44 frame: voice-note waveform bars — decorative, not tappable |
| AA contrast | PASS — `ThemeTests.testTextTokenPairsMeetAA` covers every text/surface pair light+dark |
| Dynamic Type | PASS — all `PalmyFont` roles scale (`relativeTo:`); xxxLarge shots show wrapping cards, no mid-text clipping. P2: a 7-digit amount truncates on the fixed 168pt shelf card at xxxLarge — inherent, can't break mid-number |
| States per screen | Loading: processing row (Just dropped in), "Reading…", AIJob queue pills; thinking row in Ask. Empty: sleepy-Palmy states on Today, Reminders ("Nothing to remember. Lovely."), every category screen, Meetings teaser, Ask empty state. Error: failed-extraction pill on dropped-in cards, "Retry reading" on item, composer offline fallback. Offline: Ask keyword-fallback line, voice offline slip, composer manual date picker — all present |
| Tokens only | PASS — hex grep over `Palmy/`, `Shared/`, `PalmyShare/` clean (raw hex only in `Shared/Theme/Theme.swift`) |
| App icon | **P1 OPEN** — `AppIcon.appiconset/icon.png` is still the flat solid-color placeholder (uniform 1024px PNG, no mascot/marigold mark). Needs a branded icon before TestFlight |
| Launch screen | P2 — system-generated `UILaunchScreen` (blank); no branded splash. Acceptable for MVP, flag for polish |

### ai-tells pass (P0/P1)

- No banned second-order defaults: palette is warm marigold on cream — deliberately chosen in direction-v2, not the SD1 Claude look (no terracotta/serif pairing; display face is Be Vietnam Pro throughout).
- T1/T2: Be Vietnam Pro is a real brand choice (Vietnamese market), SF used only for body roles — not an Inter/system-only look.
- C-tells: no gradients, no indigo CTAs, accent earns its 10% (dock mic, send, fills).
- L/K-tells: no centered-hero, bento-reflex, icon-in-tinted-square tiles, check-in-circle rows, or emoji icons; cards use hairlines + varied sizes per spec.
- No P0/P1 tells found. P2 notes: none beyond the app-icon placeholder above.

## Step 3b — Real notification delivery

`testAuditNotificationScheduled` launched the app with `-PalmyTestNotif`, tapped Allow on the system alert, scheduled a real `UNNotificationRequest` (`palmy.audit.test`, +75 s) and terminated the app. SpringBoard log confirms delivery while the app was dead:

```
com.apple.BulletinBoard: Publishing bulletin for section <com.palmy.app>
com.apple.UserNotificationsKit:Client Posting banner … requestIdentifier: palmy.audit.test
com.apple.BannerKit:Presenting Presentable did appear as banner
```

Timezone behaviour is covered by `ReminderTests.testFlightSuggestsThreeHoursBeforeInFlightTimeZone` and `testPastFireDateIsNotScheduled` (device tz can't be switched via simctl).

## Fixes landed in this audit

`fix(app): final audit fixes` — 44pt touch targets (above), dark onboarding + Dynamic Type xxxLarge audit coverage.

## Open items / needs owner accounts

1. **Branded app icon** (P1) — flat placeholder still in; needs a marigold/Palmy-mark icon before TestFlight.
2. **Apple Developer account** — App Attest, real-device notification/entitlement validation, TestFlight upload.
3. **Cloudflare account** — deploy the Worker proxy; point `PalmyProxyURL` at production.
4. **App Store privacy review** — the AI-disclosure copy (onboarding step 3) should be reconciled with the App Store questionnaire on third-party data sharing.
5. P2 polish: branded launch screen; xxxLarge amount truncation on 168pt shelf cards; share-extension display name renders as "Palmy" in the share sheet.
