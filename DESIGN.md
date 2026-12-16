# DESIGN.md — Palmy

Design decisions for this project. Agents: read this before any UI work.
Exact values live in `Palmy/Theme/Theme.swift`. This file holds the reasoning, constraints and refusals.
Approved reference: `docs/design/mockups/v3-pocket.html` (screenshot `docs/design/shots/v3-pocket.png`). The app must match it.
Full direction notes: `docs/design/direction-v2-marigold-pocket.md` (the "Round 3 overrides" section wins).

## Audience and job
- Who: busy individuals in Vietnam who travel and juggle bills, receipts and documents; the owner is user #1.
- Within 10 seconds of opening: see whether anything is overdue or due this week, and be one tap (or one hold of the mic) away from capturing something.
- Questions in order: Did I miss anything? → What's coming up this week? → Did my last capture land? → Where is that thing I saved?

## Direction
- One line: **Marigold Pocket — calm, precise, premium paper, looked after by one small creature (Palmy).**
- The mascot is the only cartoon element. Everything else is restrained.
- Signature interactions: the "Palmy says" bubble on Today, the marigold mic action button at the tab bar's right end, the account drawer opened from the Palmy avatar.
- References: Things 3 (calm hierarchy, generous spacing), Apple Wallet (pass shapes for travel), Linear (hairlines, tight titles).

## Brand tokens (values in Theme.swift)
| Role | Light | Dark | Job |
|---|---|---|---|
| bg | `#FAF9F7` | `#121110` | screen ground |
| surface | `#FFFFFF` | `#1B1A18` | bars, dock, drawer, sheets |
| surfaceRaised | `#FFFFFF` | `#24221F` | cards, bubbles |
| fg | `#1A1814` | `#EDEAE4` | text, icons |
| fgMuted | `#625D55` | `#A39E95` | secondary text |
| border | `#ECE9E3` | `#2E2B27` | hairlines |
| accent | `#F2A900` | `#FFC233` | marigold: primary fill only (mic, primary chips/buttons, selected drawer row tint, countdown pill tint, progress) |
| onAccent | `#1A1814` | `#1A1814` | text/icons on accent |
| danger | `#C4321C` | `#FF7B63` | overdue, destructive |
- Derived: `accentSoft` = accent 28% over bg; `dangerSoft` = danger 14% over bg. No other colours.
- Accent is never used for body text on light backgrounds (contrast). Links are fg 600.
- Radius: 8 controls/chips, 12 cards/drawer rows, 18 sheets/bubbles/big cards.
- Depth: 0.5 pt hairline border + shadow `0 1 2` fg/6% on cards only.
- Fonts: **Be Vietnam Pro** 600/700 (titles, amounts, countdowns, Palmy's speech), **SF Pro** (body, fields, labels). Scale 12/14/16/20/24/32/40. Amounts/dates tabular. Dynamic Type supported via relative sizing.
- Icons: **Solar** (480 Design, CC BY 4.0 — credit in Settings → About). Linear style for normal, Bold Duotone for selected with the duotone layer in accent. Only Solar for content icons; system back chevron stays native.
- Motion: SwiftUI springs (response 0.35, damping 0.85), transform/opacity. One orchestrated moment: a new capture drops into Today. Mascot loops subtle, stop off-screen, static under Reduce Motion. Haptics on mic start/stop, Save, Mark paid.

## Mascot — Palmy
Marigold mochi body (≈1.1× wide, flat bottom, two small feet), palm-leaf sprout (ink stem, accent leaf), ink oval eyes with surface highlight dots, mouth line, danger-25% blush, stubby arms attached to the body that hold the screen's object. States: idle, listening, reading, happy, sleepy. Drawn in SwiftUI shapes, port of the SVG in the v3 mockup. Sizes 28/36/40/44/120.

## Navigation
- **Bottom row**: one floating row 8 pt above the bottom safe area, 16 pt side margins — the tab capsule on the left, a round mic action button at its right end with a 10 pt gap (iOS 26 Music/Photos pattern). Tab capsule: surface fill + 0.5 pt hairline + subtle card shadow; three tabs — **Home** (`home-smile`), **Library**, **Notetaker** (`soundwave`); icon 24 + 11 pt label, ≥44 pt hit area, selected = bold-duotone icon + semibold label, persisted in `@SceneStorage`. Hidden tab content is ignored by VoiceOver.
- **Home header**: Palmy avatar 36 (opens the account drawer) · date (fgMuted 14) · bell 44 → pushed Reminders, with an 8 pt danger dot while anything is overdue. Under it, the "Ask Palmy or search…" bar (jumps to the Library tab with search focused).
- **Library header**: avatar (left) · "Library" + count · bell with the same overdue dot (right).
- **Account drawer** (300 pt) from the avatar or a left-edge swipe: mascot + "You" + "Stored on this iPhone", "AI reads today" usage bar (N of 50), Refer a friend (share), Settings, Account. No per-type sections: Palmy stores anything; AI tags organise it.
- **Library** = everything in one place: instant search field on top (local full-text, results as you type, no AI needed), filter chips row (Any time ▾ date-range picker, Type ▾ menu, then the most-used tags + All tags), list of item cards (thumbnail, title, tag chips, date, amount). Last row of results: "Ask Palmy: “<query>”" to hand the question to chat.
- Tags: 1–3 per item from AI (document language), editable by the user in Item detail (add/remove). Tags are searchable.
- **Mic action** (60 pt accent circle, 26 pt mic in onAccent, same hairline + shadow as the capsule) sits at the tab capsule's right end. Tap → capture session listening; hold ≥0.3 s → listen while held, release stops and the sheet stays open. While listening or held the fill shifts to accentFoot with a subtle 0.96 press scale (none under Reduce Motion). Visible on all tabs; the whole row hides while the keyboard is up. A contextual paste chip and the save toast float centered 8 pt above the row. Camera, photos, files and paste all live inside the session's attach row.
- Dates are always user-editable: every reminder shows its date/time as a tappable row (native DatePicker); every item can get or change a date (Add date / Due date) in Item detail.
- Files: Item detail shows all pages/attachments; tapping opens a full-screen viewer (swipe between pages, pinch-zoom, PDFs via PDFKit, Share/Save to Files).
- **Ask Palmy (chat)** = find and ask. Opens as a full-screen cover from the Ask bar on Today, a Palmy-says bubble, or Library's last row. Conversation design from `docs/design/mockups/v4-home-chat.html` (frames 2, 3, 5), no "+" in its composer. Details: direction doc "Round 5 overrides".
- **Notetaker tab**: header "Notetaker", meeting history grouped by day, and Ask when there are saved meetings. The empty state shows the listening mascot and what Palmy saves. A single marigold **New meeting** button with a Solar waveform sits above the dock in both states. It opens the title and consent sheet; **Start** begins recording. During a recording, the in-progress row and pill reopen it instead. The dock's Capture action is unchanged. See `docs/design/notetaker-live-activity.md` for the recording activity.
- **Meeting recording and notes**: setup offers a spoken language independent of the app language. After 20 minutes without speech, ask whether to keep recording; stop and save after one minute with no speech or response. My thoughts keeps the note editor primary and offers **Refine with AI** above it when not typing. Preview each result before replacing notes or adding a suggested reminder. Translations default to the app language; Ask can follow an explicit language request or a clearly different question language.
- Stack push for Item detail, Reminders (from the bell), Settings and Account (from the drawer); sheet for the capture session. Native back gesture.

## Facts vs. ideas
- Real: everything shown comes from the user's own captured data. Demo data (DEBUG only) mirrors the mockup content.
- Missing data → designed empty state with sleepy Palmy and one action ("Hold the mic and just talk.").

## Refusals
- No purple/blue gradients, no gradients at all, no gradient text, no glass/blur, no glow shadows.
- Exception: the voice-reactive listening glow (soft blurred field driven by audio level) on recording/dictation screens.
- No Inter/Roboto; no SF-only UI (Be Vietnam Pro carries the brand).
- No emoji icons, no tinted rounded-square icon chips, no mixed icon libraries.
- No rotated cards, rubber stamps, pencil squiggles, curled corners (round-2 cartoon look was rejected).
- No ALL-CAPS labels or eyebrows; sentence case everywhere.
- No raw hex or `Color(red:…)` outside Theme.swift.
- No fixed sidebar; no hamburger icon (the Palmy avatar opens the drawer).
- Accent never as a second meaning (not for warnings, not for links).

## Checks that can fail
- Today on iPhone 17e (small) shows, without scrolling: the Palmy-says bubble, the full "This week" first card and the dock.
- Every tappable ≥ 44 pt; body text ≥ 16 pt; contrast AA for all text/background token pairs (test in `ThemeTests`).
- `grep -rEn "#[0-9A-Fa-f]{6}|Color\(red" Palmy --include=*.swift` matches only `Palmy/Theme/Theme.swift`.
- Screenshots in `docs/design/shots/app-*.png` (light + dark, small + large) side by side with the v3 mockup look like the same app.
- UI copy is English source with Vietnamese localization; copy unchanged after restyles.
