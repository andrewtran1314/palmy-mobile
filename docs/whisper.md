# On-device transcription

With the optional multilingual Whisper Small Q5 model installed, Capture and
Dictate start the microphone immediately and decode speech in the background
with the upstream whisper.cpp 1.8.3 XCFramework. On an unconstrained connection, Deepgram Nova-3
multilingual takes over the live preview as soon as it has results. A short
audio buffer replays the start of the take when the token arrives. If the
token is too late or the connection drops, the full take is still processed
locally. Stop uses Deepgram's final text only after its closing metadata
accounts for the audio sent; otherwise it prefers the local transcript.
Only one microphone tap is needed. Whisper uses a faster greedy decode
for local previews and a five-candidate beam search for finalized speech.

Without the model, Palmy uses its existing cloud recognition path on usable
connections and falls back to Apple Speech when available. Capture and
Dictate can use server-side text formatting after recognition; local cleanup
removes obvious hesitations without guessing names or changing Vietnamese
question particles. Online meetings use realtime Deepgram. If the connection
doesn't acknowledge the end of a meeting, Palmy keeps the recording and
completes a timestamped transcript in the background before summarizing.
Manual retranscription still prefers the existing cloud service.

The app bundles the pinned runtime and its license notices, not the 190 MB
model. Choose **Settings → Offline speech → Download voice model** while online.
Palmy downloads from the pinned upstream Hugging Face revision over HTTPS,
checks the size and SHA-256, then atomically installs the model under the app’s
`Application Support/OfflineSpeech` folder. The file is excluded from backups
and lives outside account stores. Ordinary app updates and account switches
do not download it again. A different pinned model needs a new download;
uninstalling Palmy removes it.
