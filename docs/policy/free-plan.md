# Free plan — file retention and abuse guards

Server-enforced rules. This document feeds the Terms and the App Store
description; keep it exact.

## Cloud file retention

- **Free:** files (attachment originals and thumbnails) are kept in the cloud
  for **7 days after upload**, then the binary is deleted. The item itself —
  text, summary, fields, tags, search vectors — stays and keeps syncing.
  Files already on the device are never touched.
- **Pro:** cloud files are kept while the subscription is active.
- **Upgrade:** subscribing inside the window cancels the pending expiry.
- **Pro lapses:** files older than 7 days get a **7-day grace period counted
  from the lapse**, then are deleted. (Files younger than the lapse keep
  whichever window is later.)
- An expired download answers **410 `cloud_copy_expired`** — the app explains
  the text and summary are still available instead of retrying.
- `POST /v1/files/status {ids}` reports `available` / `expiring` / `expired`
  per attachment so the app can caption "kept until <date>".

## Upload limits

- Types: **JPEG, HEIC, PNG, PDF only**, verified by magic bytes server-side.
- Size: **10 MB** per file on Free, **25 MB** on Pro.
- **30 uploads/day** per Free user (1,000/day Pro).
- Uploads require sign-in — no anonymous file storage.

## AI usage

- **Not signed in (device token only):** 10 AI uses per week, plus
  **30 AI calls/day per client IP** — rotating device tokens can't farm the
  pool. Signing in with Google (or Apple) unlocks the Free 50/week.
- **Structured output only:** every AI endpoint returns JSON under Palmy's
  schemas; there is no free-text passthrough.
- **Input caps:** extract 8,000 chars on Free / 20,000 on Pro; query/reminder
  parse 300 chars; meeting summarize 60,000 chars.
- **Ask Palmy stays on-topic:** requests that aren't a search over the user's
  archive return `{offTopic: true}` and count as **0.5 of an AI use** (two
  refusals = one use). The app replies that Palmy can only search what's been
  saved.
