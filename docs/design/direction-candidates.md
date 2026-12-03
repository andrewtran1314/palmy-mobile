# Palmy — design directions (Task 3 mockup round)

Brief from owner: bright, modern, genuinely beautiful, must not look AI-made, standard iOS UX.
Mode: **Operate** (daily-use tool). Boldness is spent in ONE place per direction; everything else is quiet iOS.

Shared across all directions (not up for debate):
- iOS conventions: large title, bottom tab bar with 3 tabs (Home, Search, Reminders), Capture button in the thumb zone, sheets for Capture, stack push for Item detail. SF Symbols-style line icons, one weight.
- The job of Home, in order: (1) did I miss anything (Overdue), (2) what is coming up (Coming up), (3) did my last capture land (Recently added, with Processing / Needs review states).
- Numbers are the content: amounts and dates use tabular numerals and are the strongest text on a row.
- Danger (overdue) has its own hue, never the accent.
- Body 16pt, secondary 14pt, captions 12–13pt. Touch targets ≥ 44pt. Contrast AA verified with a tool.
- UI copy English. Document content is real Vietnamese (EVN, FPT, Vietnam Airlines, Highlands Coffee) because that is what the owner will capture.

---

## A. Ledger — cobalt, precise

One line: a calm, exact money-and-dates ledger; the boldness is the oversized tabular amount on every row.

| Role | Light | Dark |
|---|---|---|
| bg | `#F6F7F9` | `#0F1115` |
| surface | `#FFFFFF` | `#171A20` |
| surfaceRaised | `#FFFFFF` | `#1E222A` |
| fg | `#12151B` | `#E7E9EE` |
| fgMuted | `#5B6270` | `#9AA1AE` |
| border | `#E3E6EB` | `#2A2F38` |
| accent | `#2350E8` | `#6E8FFF` |
| onAccent | `#FFFFFF` | `#0F1115` |
| danger | `#C8321F` | `#FF7A66` |

- Type: system SF Pro only (Display for titles, Text for body), numbers in SF Pro tabular. Titles 600, tracking −0.02em.
- Radius 6 / 10 / 14. Depth: hairline borders, no shadows except the sheet.
- Layout: grouped inset lists, Linear-like density. Rows: title + vendor left, amount right, due label under amount.
- Memorable element: amounts set at 20pt semibold tabular, right-aligned, so a screen of bills reads like a clean ledger column.

## B. Marigold — warm, friendly

One line: a bright, warm daily companion; the boldness is a single marigold "Next up" card at the top of Home.

| Role | Light | Dark |
|---|---|---|
| bg | `#FAF9F7` | `#121110` |
| surface | `#FFFFFF` | `#1B1A18` |
| surfaceRaised | `#FFFFFF` | `#24221F` |
| fg | `#1A1814` | `#EDEAE4` |
| fgMuted | `#625D55` | `#A39E95` |
| border | `#ECE9E3` | `#2E2B27` |
| accent | `#F2A900` | `#FFC233` |
| onAccent | `#1A1814` | `#1A1814` |
| danger | `#C4321C` | `#FF7B63` |

- Accent is a fill colour only (buttons, the Next up card, selected tab). Accent is never used for text on light; links are fg with underline.
- Type: **Be Vietnam Pro** (designed for Vietnamese diacritics — the subject earns it) 600 for titles and amounts, SF Pro Text for body.
- Radius 8 / 12 / 18. Depth: one soft shadow `0 1px 2px` fg/6 on cards, hairline elsewhere.
- Layout: Next up card (marigold fill, dark ink) → Overdue row → Coming up list → Recently added.
- Memorable element: the Next up card shows the single most urgent thing with its countdown ("in 4 days") as the biggest text on screen.

## C. Raspberry — bold, rhythmic

One line: a confident, modern app built around time; the boldness is a horizontal day strip that shows the next 14 days with dots for what is due.

| Role | Light | Dark |
|---|---|---|
| bg | `#FFFFFF` | `#101012` |
| surface | `#F6F5F7` | `#19181C` |
| surfaceRaised | `#FFFFFF` | `#222126` |
| fg | `#141317` | `#ECEBEF` |
| fgMuted | `#5E5B66` | `#A09DA8` |
| border | `#E8E6EC` | `#2C2A31` |
| accent | `#C81E5B` | `#FF6B9A` |
| onAccent | `#FFFFFF` | `#101012` |
| danger | `#B54708` | `#FF9A52` |

- Danger is burnt orange here because the accent occupies the red-pink range.
- Type: **Lexend** 600 for titles and the day strip numerals, SF Pro Text for body.
- Radius 10 / 16 / 22. Depth: surface steps (bg → surface), no borders on cards, hairline separators in lists.
- Layout: large title "December" with the day strip directly under it (today highlighted, dots under due days, tapping a day filters the list) → Overdue → Coming up → Recently added.
- Memorable element: the day strip.

---

## Shared mockup content

Home (today = Thursday, 3 December 2026):
- Overdue: "Water bill" · Hawacom · 186,000 ₫ · "Was due Tue, 1 Dec".
- Coming up:
  - "Electricity bill" · EVN Hà Nội · 1,284,500 ₫ · "Due Mon, 7 Dec · in 4 days"
  - "Flight VN 255" · Hanoi → Ho Chi Minh City · "Tue, 8 Dec · 07:30 (HAN)"
  - "Internet" · FPT Telecom · 265,000 ₫ · "Due Sat, 12 Dec"
- Recently added:
  - Processing item (skeleton row) · "Reading your scan…"
  - "Highlands Coffee" · Receipt · 89,000 ₫ · "Today, 08:12"
  - "VAT invoice" · Điện Máy Xanh · "Needs review — check the amount"
  - "Passport" · Document · "Yesterday"

Capture sheet (over Home, Home dimmed): title "Add to Palmy". Four rows: "Scan document" (camera), "Choose photos", "Paste" (shows a preview of clipboard text, e.g. "Mã đặt chỗ: QH7K2P…"), "Write a note". Footer: "Works offline. Palmy reads it when you're back online."

Item detail ("Electricity bill"):
- Header: title "Electricity bill", subtitle "EVN Hà Nội · November 2026", thumbnail of the scanned page (tap to view).
- Fields list: Amount 1,284,500 VND · Due date Mon, 7 Dec 2026 · Vendor EVN Hà Nội · Billing period 1–30 Nov · Issued 30 Nov 2026 with a low-confidence marker "Check this".
- Suggested reminder card: "Remind me Sat, 5 Dec at 09:00" / "2 days before the due date", buttons "Add reminder" (primary) and "Not now".
- Toolbar: back, share, more (…).
