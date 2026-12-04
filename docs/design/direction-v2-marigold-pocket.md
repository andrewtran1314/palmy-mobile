# Palmy v2 direction — "Marigold Pocket"

Owner feedback on round 1: Marigold colours are right; the layout is a default list and not beautiful enough. Wants it beautiful from day one, a mascot, non-classic icons, a left sidebar for sections (Notes, Note taker, …), a voice button to save by speaking, and real creativity beyond default buttons.

One line: **your things are physical objects in a warm pocket, looked after by a small creature.** Bills look like torn receipts, flights like boarding passes, notes like sticky notes. Palmy, the mascot, talks to you about what needs attention.

## Round 5 overrides — final (wins over everything below)

Owner: keep the v3 Home with the bottom dock; do not replace Home with chat. Chat entry = the Ask bar.

- **Home = v3** (`v3-pocket.html` Today frame): header with Palmy avatar + date, Ask bar, Palmy-says bubble, This week shelf, Just dropped in, bottom dock (centered capsule: Camera · marigold Mic · + menu).
- **Chat ("Ask Palmy")** opens from: the Ask bar on Today, tapping a Palmy-says bubble (continues that topic), and the drawer's Search row (renamed **Ask Palmy**). Presented as a full-screen cover sliding up, with a close button top-left (Solar close/arrow-down) and "Ask Palmy" title. Inside, use the v4 conversation design: messages (R4.3), source cards, suggestion chips on an empty conversation (R4.2 item 3 without the This-week strip), composer at the bottom with a mic (voice-in-composer R4.5) and send arrow — **no "+" in the chat composer**.
- **Separation of jobs:** dock = save things (Scan, Photos, Paste, Type, Mic = voice note/reminder, v3 Voice capture sheet). Ask = find and ask. No intent guessing between the two.
- MVP behaviour of Ask: the question goes to `parseQuery` → `SearchIndex`; Palmy answers with a locally computed summary ("I found 5 receipts from November matching "coffee" · 412,000 ₫ in total.") + up to 3 source cards + "See all 5". Offline → keyword search with the line "Offline — searched by keyword." Generative answers over document content come in v1.
- R4's This-week strip, "+" menu and composer-replaces-dock are dropped.

## Round 4 (superseded by Round 5 where they conflict) — Home is a conversation with Palmy

Owner: add AI chat (ask questions about your stuff), placed at the centre of the main screen. Decision: **Home = chat.** Answer logic (LLM over your documents) is built later (v1); MVP ships the UI and the parts that already work (search via `parseQuery`, notes and reminders via `parseReminder`).

**R4.1 One entry point.** The composer at the bottom is the only input on Home: "Tell Palmy anything" — a question, a note or a reminder, typed or spoken. Palmy decides the intent. Capture paths (Scan, Photos, Paste, Files) live behind the composer's "+".

**R4.2 Home layout (top → bottom)**
1. Header: Palmy avatar 36 (opens drawer) · "Thursday, 3 December" (fgMuted 14) · trailing bell icon with a count dot when anything is overdue (opens Reminders).
2. **This week strip**: a single horizontally scrolling row of compact cards (height 64, width fits content, r12, hairline): icon 16 + title 14/600 + second line 12. Overdue first, with a "Overdue · 2 days" danger pill as its second line; then "Electricity · in 4 days", "VN 255 · Tue 8, 07:30", "Internet · Sat 12". Tapping opens the item.
3. **Conversation** (fills the middle, scrolls). Start-of-day state:
   - Palmy 88 (idle) centred, "Good morning." in BVP 24/700 under it, then fgMuted 15 "Ask about your bills, trips and notes — or just tell me something to remember."
   - Palmy's first message (left bubble, Palmy 28 at its foot): "Your water bill was due Tuesday. Paid it already?" + chips "Mark paid" (accent) · "Remind tonight".
   - Suggestion chips (wrap, 2 rows, outline r18, 14/500): "What's due this week?", "Coffee spending in November", "When is my flight?", "Find my passport".
4. **Composer** (replaces the dock; floats above the home indicator / keyboard): surface pill 56 tall, hairline + card shadow; leading "+" button 40; placeholder "Tell Palmy anything…"; trailing raised marigold mic 52 (rises 8 pt). When text is entered, the mic morphs into a send arrow (same accent circle). Hold mic = talk while held; tap = start/stop.

**R4.3 Messages**
- User: right-aligned bubble, `accentSoft` fill, fg 16, r18 with 6 pt tail corner bottom-right.
- Palmy: left-aligned, `surfaceRaised` + hairline, r18 with 6 pt corner bottom-left, Palmy 28 beside the last bubble of a group. Text 16 SF (Palmy's speech in BVP 600 only for short system lines like the greeting).
- Answers can embed **source cards** (mini item cards inside the bubble: icon + title + amount/date + "Open"), max 3, then "See all 5" link. Every factual answer shows its sources.
- Activity appears in the stream as quiet event rows (centred, fgMuted 13 with a 16 icon): "Read your Highlands Coffee receipt · 89,000 ₫" — tap to open.
- Thinking: Palmy 28 in reading state + three-dot shimmer-free pulse (opacity only).
- Saved confirmation for notes/reminders: Palmy happy 28 + a compact slip card "Reminder · Pay internet · Fri 11 Dec, 09:00" with "Undo".

**R4.4 "+" menu**: a small sheet (detent ~300) with 4 large rows: Scan document, Choose photos, Paste (shows clipboard preview), Import file. Same Solar icons.

**R4.5 Voice in the composer**: holding the mic expands the composer upward into a listening panel (height ~220, surface, r18 top): Palmy 64 listening with rings, live transcript (BVP 20, unfinal words fgMuted), "Release to send · Slide left to cancel" hint. Release → the transcript becomes a user bubble.

**R4.6 Where things moved**: "Just dropped in" is gone from Home (it's in the drawer sections and as activity rows). The bottom dock is gone (composer + "+" replace it). The full-screen Voice capture sheet is replaced by R4.5.

**R4.7 Mockup frames for v4** (light + dark rows): (1) Home start of day, (2) Home conversation — user asks "How much did I spend on coffee in November?", Palmy answers "You spent 412,000 ₫ on coffee in November, across 5 receipts." with 3 source cards (Highlands Coffee · 12 Nov · 89,000 ₫; Phúc Long · 18 Nov · 75,000 ₫; The Coffee House · 25 Nov · 64,000 ₫) + "See all 5", then an activity row, then user "Nhắc tôi đóng tiền internet trước ngày 12" → saved reminder slip, (3) Composer listening (R4.5), (4) "+" menu open, (5) Home with keyboard up and text typed ("When is my fl|") showing send arrow.

## Round 3 overrides (owner feedback on round 2 — these win over sections below)

Owner: mascot is good; components feel too cartoonish; sidebar should normally be hidden; icons not good enough — find better, more beautiful ones.

**R3.1 Navigation: hidden drawer, not a fixed rail.** Replaces section 4.
- Hidden by default. Content gets the full 390 width.
- Open by tapping the Palmy avatar (36 pt, top-left of the Today header, idle state) or swiping right from the left edge on root screens (no conflict with Back, root screens have none).
- Drawer: 300 pt panel from the left, `surface`, content behind dims (fg 30%) and shifts right 24 pt. Header: Palmy 40 + "Palmy" + "Thursday, 3 December". Rows 52 pt: icon 24 + label 17 + trailing count in fgMuted (Bills 3, Travel 1, Docs 2, Notes 4); "Meetings" row with a "Soon" pill. Current row: accentSoft background, radius 12. Footer rows: Search, Settings.
- Category screens (Notes etc.) show the Palmy avatar top-left too, so the drawer is always one tap away.

**R3.2 Tone down: refined paper, one playful character.** The mascot is the only cartoon element. Everything else is calm, precise, premium.
- No rotations on any card. No rough-edged stamps. No pencil squiggles. No curled corners.
- Bills keep one paper cue only: a thin perforation line (dashed `border`, with two 6 pt semicircle notches at its ends) separating the amount area from the meta area. No zigzag edges.
- Boarding pass keeps its side notches + dashed tear line (functional, elegant).
- Notes are plain cards: radius 12, hairline border, title 16/600 + 2–3 lines body. The voice note card keeps its waveform (accent bars) + duration.
- Overdue = a status pill "Overdue · 2 days" (12/600, danger text on dangerSoft), not a stamp. "Check this" = small pill (fgMuted text on border-tinted fill) with an info icon.
- Shadows: hairline border + `0 1px 2px` fg/6 only. Radius family 8 / 12 / 18.
- Palmy-says bubble: `surfaceRaised`, hairline border, radius 18 with a 6 pt tail; text 16/600 BVP; chips 36 pt. Mascot 44 beside it.
- This week shelf: cards 168×140, upright, 12 pt gap, third card peeks. Card: kind label 12 fgMuted with icon 16, title 15/600, amount 22/600 BVP tabular, bottom row "Mon 7" left + countdown "in 4 days" right (accent-ink: fg 600 on accentSoft pill for ≤ 7 days).
- Just dropped in: one consistent 2-column grid, equal card heights per row (no masonry), processing card full width with the reading mascot 40.
- Item detail: the receipt becomes a clean card (radius 18) with the perforation line under the amount; dotted leaders stay (they read well); original photo is a thumbnail (64×84, radius 8) top-right of the card, tap to open.
- Dock: stays (centered surface capsule, marigold mic inside the pill) — it's the signature interaction.

**R3.3 Icons: pick from proven, beautiful libraries.** Drop the hand-drawn set. Build a comparison sheet of 3 candidate libraries rendered with the same 16 glyphs (Today, Bills, Travel, Docs, Notes, Meetings, Search, Settings, Scan, Photos, Paste, Type, Mic, Bell, Calendar, Receipt), each in normal and selected state, at 24 and 32 pt, light + dark, plus one Today frame using that set:
- **Solar** (480 Design, CC BY 4.0) — "Bold Duotone" for selected, "Linear" for normal. Duotone layer in accent.
- **Phosphor** (MIT) — "Duotone" for selected, "Regular" for normal; official SwiftUI package.
- **Hugeicons Free** (MIT) — "Stroke Rounded"; selected = same glyph with accentSoft circle behind.
Source the SVGs via the Iconify API (`https://api.iconify.design/<prefix>/<name>.svg`, prefixes `solar`, `ph`, `hugeicons`), saved locally under `docs/design/mockups/icons/<set>/`. Owner picks one set; the app ships only that set (SVG → asset catalog, template rendering).

Mode: still Operate, so every creative choice must make the information faster to read, not slower. Information order on Today stays: needs attention → this week → just added.

## 1. Tokens (Marigold, unchanged hexes + roles)

| Role | Light | Dark |
|---|---|---|
| bg | `#FAF9F7` | `#121110` |
| surface | `#FFFFFF` | `#1B1A18` |
| surfaceRaised (paper) | `#FFFFFF` | `#24221F` |
| fg (ink) | `#1A1814` | `#EDEAE4` |
| fgMuted | `#625D55` | `#A39E95` |
| border | `#ECE9E3` | `#2E2B27` |
| accent (marigold) | `#F2A900` | `#FFC233` |
| onAccent | `#1A1814` | `#1A1814` |
| danger | `#C4321C` | `#FF7B63` |

No new hexes. Derived tints only via `color-mix` of these tokens:
- `accentSoft` = accent 28% over bg (icon blobs, selected rail item, mascot shadow)
- `dangerSoft` = danger 14% over bg (late stamp fill)
- `paperShadow` = `0 1px 0 border, 0 6px 14px` fg/7 — the only shadow, used on paper objects so they sit on the desk.

Type: **Be Vietnam Pro** (600/700) for titles, amounts, countdowns and the mascot's speech; **SF Pro Text** for body and fields. Scale 12/14/16/20/24/32/40. Amounts and dates tabular.

Radius: 8 controls, 12 cards, 18 sheets; paper objects use their own shapes (below), not generic radius.

## 2. Mascot — Palmy

- Body: a soft marigold seed/mochi shape (slightly wider at the bottom, like it is sitting), flat `accent` fill, no outline.
- A single small palm-leaf sprout on top, drawn as an ink (`fg`) line with an `accent` leaf — this is the silhouette people remember.
- Face: two ink oval eyes, a tiny mouth line; blush = `danger` at 25%.
- Two stubby arms that hold things (a slip, a mic, a magnifier). Arms are what make it useful, not decorative: it holds the thing the screen is about.
- Sizes: 28 (inline avatar), 56 (speech row), 120 (voice screen, empty states).
- States (each a separate drawing + loop, all respect reduced motion):
  - **idle**: blinks every ~4 s, sprout sways 3°.
  - **listening**: leans forward, eyes wide, 3 concentric rings pulse from the mic it holds, amplitude follows the voice level.
  - **reading** (processing a capture): eyes move left-right behind a tiny magnifier, a scan line passes over the slip it holds.
  - **happy** (saved / done): squash 0.92 → stretch 1.06 → settle, eyes become `^ ^`.
  - **sleepy** (empty states, night): eyes closed lines, small "z" drifting.
- Implementation in the app: drawn in SwiftUI `Shape`/`Canvas`, animated with `PhaseAnimator`/`KeyframeAnimator` and springs. No Rive/Lottie dependency in MVP (can swap to a Rive state machine later if we hire an illustrator).

## 3. Icons — custom "pocket" set

Not a stock library. A small custom set drawn on a 24 grid:
- 1.75 px ink stroke, round caps/joins, slightly imperfect hand-drawn curves (no perfect circles).
- Each icon has one `accentSoft` blob drawn offset 2 px down-right behind the stroke, like a riso print slightly off-register. Selected state: blob becomes full `accent`.
- Set: Today (sun rising out of a pocket), Bills (receipt with zigzag tear), Travel (boarding pass with notch), Docs (page with folded corner and a clip), Notes (sticky note with curled corner), Meetings / Note taker (two overlapping speech bubbles with a waveform), Search (magnifier with a sparkle), Settings (a small knob/dial, not a gear), Scan (corner brackets around a page), Photos (two stacked polaroids), Paste (clipboard with a tab), Type (pencil writing a squiggle), Mic (round mic with a sound wave), Bell (bell with a tiny tick).
- Fallback when a glyph is missing: Phosphor (official SwiftUI package), Regular weight, re-coloured to the same stroke + blob treatment. Never mix in SF Symbols for content icons (system chrome like the back chevron can stay native).

## 4. Navigation — left rail

- A slim left rail, 64 pt wide, full height, `surface` with a hairline right border. Always visible on Today and category screens; hidden on Item detail and Voice.
- Top: Palmy mascot avatar (28) = Today. Then: Bills, Travel, Docs, Notes, Note taker. Bottom: Search, Settings.
- Each item: 48×56 target, icon + 11 pt label under it. Selected: full accent blob + label in fg 600. Others: label fgMuted.
- Note taker shows a small "Soon" tag (meetings are phase 3); tapping it opens a teaser with the sleepy mascot, not a dead end.
- The rail is fixed in MVP (no collapse).
- Rationale vs. iOS bottom tabs: the owner asked for a sidebar; we keep thumb reach by putting all capture actions in the bottom dock (section 6), so the rail is for browsing, not for frequent actions.

## 5. Today (Home) — a desk, not a list

Main column (390 − 64 = 326 pt wide, 16 pt side padding):

1. **Header**: small date line "Thursday, 3 December" (fgMuted, 14), then the **Ask bar**: a pill "Ask Palmy or search…" with the search icon (opens Search).
2. **Palmy says** (needs attention): mascot (56, idle, holding a tiny slip) beside a speech bubble on `surfaceRaised`:
   - "Your water bill was due Tuesday. Paid it already?" — buttons as two inline chips: "Mark paid" (accent fill) · "Remind tonight" (outline).
   - Under it a second, smaller bubble that can be swiped: "Electricity is due Monday. I'll remind you Saturday at 9." — chip "Sounds good" · "Change".
   - The bubble is the overdue + suggested-reminder UI. One bubble visible at a time, a "1 of 2" dot pager.
3. **This week** — a horizontal shelf of paper objects (scrolls sideways, cards ~150×190, slightly overlapping by 12 pt, each rotated −1.5°…+1.5°):
   - Water bill: receipt slip with zigzag top edge, big "186,000 ₫", rubber stamp "LATE" — rotated −8°, `danger` 2 px border + `dangerSoft` fill, slightly rough edge. (The stamp is the only ALL-CAPS word in the app; it's a stamp, not a label.)
   - Electricity bill: receipt slip, "1,284,500 ₫", "Mon 7", countdown "4 days" in Be Vietnam Pro 32.
   - Flight VN 255: boarding pass with side notches and dashed tear line, "HAN → SGN", "Tue 8 · 07:30".
   - Internet: receipt slip, "265,000 ₫", "Sat 12".
4. **Just dropped in** — a 2-column staggered grid (masonry heights by content):
   - Processing: a slip held by the mascot in **reading** state, "Reading your scan…".
   - Highlands Coffee: small receipt, "89,000 ₫", "08:12".
   - VAT invoice (Điện Máy Xanh): page with folded corner, a pencil-squiggle underline under "Check the amount" (fgMuted).
   - Passport: document page with a clip, "Yesterday".
5. **Bottom dock** (thumb zone, floats 12 pt above the home indicator, centered and hugging its content): a `surface` capsule with three touch points — Camera (52) · 56 pt marigold **Mic** · + menu (52). No visible labels. Mic: tap = dictate; press-and-hold ≥0.3 s = hold-to-talk (release finishes the take in the voice sheet). Light haptic on hold start. + opens Type a note / Choose photos / Import file / Paste. A contextual paste chip appears 8 pt above the dock when the clipboard has content.

## 6. Voice capture

Full-screen sheet over the dimmed desk (no blur):
- Big mascot (120) in **listening** state holding the mic, rings follow the voice.
- Live transcript in Be Vietnam Pro 24, words appear as spoken: "Nhắc tôi đóng tiền internet trước ngày 12".
- Below, Palmy's understanding as a paper object being "written": a reminder slip "Pay internet · FPT Telecom" / "Fri, 11 Dec · 09:00" / "1 day before it's due".
- Actions: "Save" (accent, big, bottom) and "Edit" (text), plus a small "Language: Tiếng Việt" switcher chip.
- When saved: mascot **happy**, the slip flies down into the desk (the one orchestrated motion in the app).

## 7. Item detail — the paper itself

- The bill is shown as one big receipt (zigzag top and bottom edges) on the desk, with the scanned photo peeking behind it (tap to flip to the original).
- Inside the receipt: vendor "EVN Hà Nội", title "Electricity bill · November 2026", the amount huge (Be Vietnam Pro 40), then receipt lines with dotted leaders: Due date ……… Mon, 7 Dec 2026 / Billing period ……… 1–30 Nov / Issued ……… 30 Nov 2026 with a pencil squiggle under it + "Check this".
- A stamp "Reminder · Sat 5 Dec 09:00" in ink outline sits on the receipt once added; before that, Palmy (28) peeks from the receipt edge with a bubble "Remind you Saturday at 9?" chips "Yes" · "Pick a time".
- Top: native back chevron "Today", share, more.

## 8. Notes (a category screen)

- Rail selected = Notes. Title "Notes" (Be Vietnam Pro 32) + count.
- Sticky notes in a 2-column staggered grid, paper `surfaceRaised`, curled corner, slight rotation, handwritten-feel is NOT used — text stays SF Pro (readability).
- Content: "Ideas for Tết gifts — tea for bố, scarf for mẹ", "Car service at Honda Mỹ Đình, ask about brake pads", "Book list: Sapiens, Atomic Habits", a voice note card with a waveform and "0:18" and its transcript first line "Gọi lại cho anh Tuấn về hợp đồng…".
- Empty-state preview (small inset frame or as a 2nd variant): sleepy mascot "No notes yet. Hold the mic and just talk." 

## 9. Motion

- UI: SwiftUI springs (response 0.35, damping 0.85), transform/opacity only, 200–350 ms.
- One orchestrated moment: a new capture drops into the desk (slip falls in with a little rotation and the shelf makes room).
- Mascot loops are subtle and stop when the screen is not visible; Reduce Motion → static poses.
- Haptics: mic start/stop, Save, Mark paid.

## 10. What we deliberately keep standard

Native back gesture and chevron, native share sheet, native date/time pickers, system text fields and keyboard, Dynamic Type, VoiceOver labels on every paper object ("Electricity bill, 1,284,500 dong, due Monday 7 December, in 4 days").

## v6 — capture session + home tabs (overrides sections 1–6)

- **One capture = one item, mixed inputs.** The user never picks a type. Any entry point (bar field, mic tap, mic hold, camera scan, paste chip, photos, files) opens the **capture session sheet** (detents .medium/.large, opaque `bg`, drag indicator). It shows right-aligned user bubbles + attachment thumbnails (images, PDF tiles, removable) and ONE live Palmy bubble that updates in place: "I'll remind you …" (+ Change → date picker), "When is it due?" chips (Today · Tomorrow · Pick a date), "Got N photos…", or "I'll keep this as a note." Voice takes are cleaned locally (TranscriptCleaner: fillers, whitespace, capital, period); the raw text is kept as the item's `originalText` field → item detail shows "Palmy tidied this · Show original". Save is one tap → toast "Saved · 🔔 …" with Edit + Undo (5 s). "Discard this?" only when the session has content.
- **Save bar** (replaces the v5 dock): one full-width capsule, 16 pt side margins — camera 44 · "Save something for Palmy…" field · marigold mic 48. Tap anywhere opens the session; mic hold ≥0.3 s = hold-to-talk, release stops listening and the sheet stays open; slide left >80 pt cancels. The paste chip stays above it and opens the session prefilled.
- **Home header**: Palmy avatar 36 → account drawer · date (fgMuted 14) · search 44 → All tab focused · bell 44 → Reminders pushed; 8 pt danger dot while anything is overdue, a11y label with the count.
- **Today | All tabs** under the header: underline style, swipeable (paged TabView), persisted in @SceneStorage. All = Library embedded without its own header.
- **Account drawer** (replaces the nav drawer; Meetings returns later as a third Home tab): mascot + "You" + "Stored on this iPhone"; "AI reads today" N of 50 thin progress bar (real AIJobQueue counts); Refer a friend (ShareLink, text only); divider; Settings and Account (pushed, back chevron). No fake email, no Help/Support rows yet.
- **Backend `cleanedText`**: extraction may return the user's own text tidied (diacritics restored, codes/numbers/URLs/names verbatim) for typed/dictated notes only; ≤4000 chars, dropped when invalid, never a 502. The app applies it to text/voice items and stores the original under `originalText`.

## v7 — tab bar + floating mic (overrides the v6 save bar and Today|All tabs)

- **Bottom tab bar** replaces the underline tabs: a floating capsule (16 pt side margins, surface, 0.5 pt hairline, subtle shadow, 8 pt above the bottom safe area) with three tabs — **Home** (`home-smile` linear → bold-duotone when selected), **Library**, **Notetaker** (`soundwave` linear → bold-duotone). Icon 24 + 11 pt label, ≥44 pt hit, `.isSelected` trait, persisted in `@SceneStorage("palmy.tab")`. All three contents stay mounted (sheets keep working); hidden tabs are `accessibilityElementsHidden`.
- **Mic action button** (v8: moved into the row, iOS 26 Music/Photos style): a 60 pt accent circle with a 26 pt mic in onAccent sits at the capsule's right end with a 10 pt gap — same hairline + shadow as the capsule. While listening/held the fill shifts to accentFoot with a subtle 0.96 press scale (none under Reduce Motion). Tap = session listening; hold = listen while held, release keeps the sheet open. Visible on all tabs; the whole row hides with the keyboard. Paste chip + toast sit centered 8 pt above the row.
- **No more save bar**: camera, photos, files and paste are the session's own attach row; the bar's capsule and bg band are gone.
- **Headers**: Home = avatar · date · bell (with overdue dot); Library regains its own header (avatar · "Library" + count · bell). Notetaker = placeholder screen (mascot listening 120, "Meeting notes are coming", "Coming soon" pill) — its record button arrives with the feature.
- **Session typing**: tapping the text field stops listening and focuses the keyboard; denied mic/speech permission opens the session in keyboard mode with "Microphone is off — type instead." + Settings link.
