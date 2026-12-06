# Palmy keyboard — plan

## Phase 1 (shipped): dictate-anywhere via the clipboard

Entry points: the "Dictate with Palmy" App Intent (Action Button /
Shortcuts), a Control Center control (iOS 18+), and a Lock Screen widget.
All open the app's dictate sheet — listening starts immediately with the
live transcript, waveform and glow. Style chips (As spoken, Message,
Email, Note, Bullets + tone) shape the text; Done copies it to the
clipboard ("Subject: …" on the first line for email) and offers Share…,
Save to Palmy, Dictate again. The user returns to the app they came from
with the system back-navigation.

- "As spoken" is free (local `TranscriptCleaner`); the rest call
  `POST /v1/format` — 1 AI use, 402 falls back to As spoken.
- Voice seconds are reported only when the take ran on cloud STT; the
  on-device Apple engine is free.
- The mic is not available to keyboard extensions, which is why dictation
  must open the app — this clipboard flow is the shipping substitute until
  the keyboard exists.

## Phase 2: real keyboard extension (future)

Architecture agreed with the owner:

- **The keyboard opens the host app once per session.** Keyboard
  extensions cannot use the microphone, so recording always happens in
  the app process. The mic key launches the app via a custom URL /
  App Intent.
- **The app records in the background.** The dictate session keeps
  running after the user swipes back to their app (same plumbing as the
  minimized-meeting recorder: tap → transcription, low CPU).
- **Text passes through the App Group.** The app writes the formatted
  text (or the cleaned transcript chunk) to the shared container; the
  keyboard polls or is woken via Darwin notification.
- **Insertion uses `textDocumentProxy`.** The keyboard reads the pending
  text and inserts it at the cursor; it must never hold or log the text
  beyond insertion.
- **Full Access is required** — the keyboard needs network off, so all
  formatting happens in the app, never in the extension. The extension
  only renders the mic key, a status strip and the insertion.
- **Mic is not allowed in extensions** — any UI that looks like
  "recording in the keyboard" is actually a window into the app-side
  session.

## Open questions

- Return flow: iOS has no API to re-focus the host app's text field after
  the keyboard launches the app; the "◀ back" breadcrumb is the only
  reliable path, so the dictate sheet stays the compact fast path even
  when the keyboard exists.
- Whether the app group bridge should also carry a small undo buffer
  (last insertion) is deferred to the keyboard design review.
