# Notetaker — Live Activity & Dynamic Island (planned, not built)

Status: approved direction, deferred. The Notetaker tab ships as a placeholder until this phase.

## Goal
Recording a meeting must not require keeping Palmy open. While recording, the
user can glance at, pause and stop it from the Dynamic Island and the Lock
Screen; afterwards the same surface tells them the notes are ready.

## Surfaces

**Dynamic Island — compact** (another app in front)
- Leading: 16 pt Palmy mark (leaf sprout on a marigold dot).
- Trailing: level bars + elapsed time `12:34` (tabular digits).

**Dynamic Island — minimal** (another Live Activity also running)
- Marigold recording dot only.

**Dynamic Island — expanded** (long-press)
- Title (meeting name, default "Meeting · 14:05"), elapsed time.
- Latest transcript line, one line, truncated head (`…chốt ngân sách quý 1 trước thứ 6`).
- Buttons: Pause/Resume, Stop & save (App Intents — interactive, iOS 17+).

**Lock Screen**
- "Palmy · Recording" + red/marigold dot + elapsed time.
- Title, static level bars, latest transcript line.
- Buttons: Pause/Resume, Stop & save.

**After stop**
- Activity switches to "Meeting notes ready ✓ · 42 min · 3 to-dos", first to-do,
  "Open notes" button; dismissed after the user opens it or after the system timeout.
- Offline: "Saved · summary when you're back online".

Every tap on the island or Lock Screen deep-links to that recording in the Notetaker tab.

## Entry points (start recording without opening the app)
- Notetaker tab record button (primary).
- Action Button (iPhone 15 Pro and later) via App Intent.
- Control Center control "Record meeting" (iOS 18+).
- Lock Screen widget + Siri / Shortcuts phrase "Record a meeting with Palmy".

## Visual rules
- Island and Lock Screen use the system dark material; the only accent is
  marigold (recording dot, sprout). No gradients, no glass of our own.
- SF Pro for text; elapsed time uses `Text(timerInterval:)` with monospaced digits
  so it ticks without app updates.
- Mascot appears only as the small sprout mark on the island; the full mascot
  may appear on the Lock Screen at ≤32 pt.
- Copy is short: one title line, one transcript line, two buttons.

## Technical constraints (ActivityKit)
- Requires a Widget Extension target hosting the Live Activity UI; shared App Group for state.
- Updates come from the app while it records in the background (UIBackgroundModes `audio`);
  no push server needed for MVP.
- Updates are throttled by the system: transcript line and level bars refresh every few
  seconds, not per word. Continuous custom animation is not available; only the timer ticks.
- Activity lives up to ~8 h active (+ a few hours on the Lock Screen) — enough for meetings.
- The system orange microphone indicator is always shown while recording; this is expected.
- Audio is written to disk first (never lose a recording); transcription runs on device
  (iOS 26 `SpeechAnalyzer` for long-form where available, chunked `SFSpeechRecognizer` fallback).
- Summary, decisions and to-dos come from the Worker once AI is live; to-dos with dates become
  reminders through the existing ReminderPlanner.

## Consent
At record start show one line: "Ask everyone before you record." (localized), as Wispr does.
Recording only captures what the iPhone microphone hears — not phone or video calls.

## Done criteria for the phase
- Record → lock phone → pause/resume/stop from the Lock Screen and the island works.
- Elapsed time stays accurate for a 60-minute recording; app relaunch restores the activity.
- Stop produces a meeting item (audio attachment + transcript) even offline.
- Light/dark island and Lock Screen screenshots reviewed against this doc.
