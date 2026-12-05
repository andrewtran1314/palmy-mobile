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

## Audio sources (decided direction)

Sources selectable at record start and switchable while recording: **Microphone**, **This iPhone's audio**, **Both**. A **mute mic** toggle sits next to the stop button and on the Live Activity.

- **iOS — microphone**: AVAudioEngine/AVAudioRecorder, works in the background with `UIBackgroundModes audio`. Covers in-room meetings and calls on speakerphone.
- **iOS — other apps' audio**: iOS does not let an app tap another app's audio directly. The supported route is a **ReplayKit Broadcast Upload Extension** (`RPBroadcastSampleHandler`), started by the user from an in-app `RPSystemBroadcastPickerView` or Control Center → Screen Recording → Palmy. It receives `.audioApp` (system/app audio) and optionally `.audioMic` sample buffers.
  - Constraints: the user must start it explicitly each time; iOS shows the red screen-recording indicator; the extension has a tight memory limit (~50 MB), so it streams/encodes audio to the App Group container and drops video frames; DRM-protected audio is silent; phone (cellular) and FaceTime call audio are not delivered; whether third-party VoIP meeting audio (Zoom, Meet, Teams) arrives must be verified per app on device before we promise it.
  - The extension writes chunks to the App Group; the main app transcribes (Soniox async, or real-time from the chunks) and builds the meeting item. Audio is deleted after transcription — never stored or synced.
- **macOS (future Palmy for Mac)**: capture system audio with **ScreenCaptureKit** (macOS 13+, `SCStream` with `capturesAudio`) or **Core Audio process taps** (macOS 14.2+), plus the microphone, mixed or as separate speaker channels. This is the robust path for online meetings.

Copy: "Record a meeting from your microphone, from other apps on this iPhone, or both. Ask everyone before you record."

## Reference: how Granola does it (checked against docs.granola.ai)

- macOS/Windows: captures system audio from meeting apps plus the mic; transcript bubbles are split by source (system = others, mic = you).
- iPhone/Android: microphone only (built-in or Bluetooth). In-person meetings and sound from nearby devices. Their docs state phones don't let apps capture other apps' audio, so they do not transcribe Zoom/Meet calls on mobile; they recommend joining from the desktop.
- Phone calls on iPhone: only outbound calls placed through Granola's own in-app dialer (likely a VoIP/telephony provider; not documented).
- UX worth copying: Live Activity "taking notes" with timer and end control; calendar prompt to start, never auto-records; auto-stop after 15 min without audio; cached audio deleted after transcription.

Palmy plan: ship mic capture with mute toggle, Live Activity and auto-stop on iPhone. Prototype ReplayKit system-audio capture and test it on device with Zoom/Meet/Teams before promising it; if it fails, guide users to speakerphone or the future Mac app. In-app dialer deferred.
