# Live Shot List — Phase 1: Live Transcription MVP

Native iOS app (Swift/SwiftUI) that captures dialogue from an explicitly-selected
audio input — built for a DJI Mic 2 transmitter paired directly to the iPhone
over Bluetooth, alongside (not interfering with) the existing DJI Mic 2 →
ARRI Alexa XT camera-audio path — and streams it to Deepgram for real-time,
punctuated transcription. This build is audio pipeline only. No shot-list
generation, no LLM. See `LiveShotList/Transcription/TranscriptConsumer.swift`
for the seam Phase 2 attaches to.

## This was written without a Mac in the loop

The environment this was built in has no Swift/Xcode toolchain at all —
nothing here has been compiled, run in Simulator, or run on a device. It's
been written carefully and the riskiest sections are heavily commented with
the specific reasoning and uncertainty behind each choice, but **your first
build on an actual Mac is the first time any of this code has been checked
by a compiler.** Expect to fix at least minor issues there. Bluetooth audio
input specifically cannot be exercised in Simulator under any circumstances
— see the hardware checklist below.

## One-time setup

```bash
brew install xcodegen
cd LiveShotList
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
# edit Config/Secrets.xcconfig, set DEEPGRAM_API_KEY to a real key from
# https://console.deepgram.com/
xcodegen generate
open LiveShotList.xcodeproj
```

In Xcode: select your Development Team under Signing & Capabilities (project
uses `CODE_SIGN_STYLE: Automatic`), then build and run on a physical iPhone
— not Simulator, for the reason above.

Re-run `xcodegen generate` any time you add, remove, or rename a source file.
The `.xcodeproj` itself is generated (gitignored) — `project.yml` is the
source of truth, and you never hand-edit project file references.

## Why XcodeGen instead of a committed `.xcodeproj`

This was built with no way to compile and verify a hand-authored
`project.pbxproj` — that file format is fragile XML-adjacent state with a
lot of ways to go subtly wrong with zero feedback. XcodeGen generates a
guaranteed-valid project from a plain YAML spec (`project.yml`) instead, and
it's trivial to regenerate correctly as the project grows.

## Architecture

```
AudioSessionManager   → owns AVAudioSession: category/route config, input
                         picker data, route-change + interruption handling
AudioCaptureEngine    → AVAudioEngine tap + AVAudioConverter → 16-bit/16kHz PCM
DeepgramStreamingClient → WebSocket to Deepgram, interim/final results,
                         keepalive, reconnect-with-backoff
TranscriptionSession  → orchestrates the three above, owns session state
                         and session-relative timestamps
SessionStore          → the one TranscriptConsumer wired up in Phase 1:
                         continuous local JSON persistence + plain-text export
TranscriptConsumer    → protocol seam for Phase 2's shot-list generator
```

Each file most likely to break in the field —
`Audio/AudioSessionManager.swift` and `Audio/AudioCaptureEngine.swift` —
carries inline comments explaining exactly what's uncertain and why a
particular API/option was chosen over the alternative.

## What must be verified on real hardware (in this order)

1. **DJI TX-B actually appears in the input picker over Bluetooth, and
   selecting it actually switches the active route.** This is the single
   biggest unknown in the whole build. If it doesn't show up: check that
   it's paired in iOS Settings → Bluetooth first (the app only lists what
   `AVAudioSession.availableInputs` already reports, it doesn't do its own
   Bluetooth scanning). If it shows up but selecting it doesn't switch the
   active route (the on-screen active input name doesn't change, or
   `routeWarning` fires immediately) — the first thing to check is the
   category/options in `AudioSessionManager.activate()`
   (`.playAndRecord` + `.allowBluetoothHFP`); see the comment block there
   for the reasoning and what to try instead if it's wrong.

2. **What sample rate you actually get.** Console.app (connect the iPhone,
   filter subsystem `com.opcalifornia.liveshotlist`, category `audio`) will
   log the native format the moment capture starts. Confirm it matches what
   you'd expect for HFP (likely 8kHz, possibly 16kHz wideband depending on
   the transmitter's firmware/codec) — don't assume, read the log.

3. **Camera audio path is untouched.** Confirm the DJI Mic 2 TX-A →
   RX → Alexa XT path keeps working normally with TX-B connected to the
   phone at the same time. Nothing in this app should be able to interfere
   with it (it never touches anything but the phone's own audio session),
   but this is worth a direct check before trusting it on a real shoot.

4. **A DJI TX battery-dies/walks-out-of-range mid-session doesn't crash the
   app**, and the fallback to the built-in mic is loudly visible
   (`routeWarning` banner), not silent.

5. **Background behavior**: lock the screen (or switch apps) mid-session
   and confirm capture + transcription keep running, the level meter and
   transcript keep advancing when you come back, and idle-lock stays
   disabled for the duration.

6. **Interruptions**: take a phone call (or trigger Siri) mid-session,
   confirm it pauses cleanly and resumes after — check the transcript for a
   reasonable gap marker rather than corrupted/duplicated text around the
   interruption.

7. **The full 3-hour claim.** Battery drain, thermal throttling, whether
   the WebSocket genuinely survives that long backgrounded, and whether
   `AVAudioSession.mediaServicesWereResetNotification` ever actually fires
   in practice are all things no amount of code review substitutes for.
   Watch Console.app logs during a real long run.

8. **Reconnect behavior on a real network drop** (toggle Airplane Mode
   mid-session): connection indicator should go Reconnecting → (if it drags
   on) Failed while still silently retrying underneath, then Connected
   again once network returns, with a `[connection interrupted — Ns not
   transcribed]` marker in the transcript for the gap.

## Known, deliberate limitations (not bugs)

- **Gaps during a reconnect are real gaps**, not retroactively filled in.
  Deepgram's live API isn't a resumable stream — audio spoken while
  disconnected is not buffered and replayed. The transcript marks the gap
  explicitly instead of pretending continuity.
- **No auto-reselection** if a previously-chosen Bluetooth device drops and
  later comes back. Silently swapping the live audio source mid-take seemed
  worse than surfacing the drop and letting you reselect deliberately.
- **Export is a plain local ShareLink (AirDrop/Messages/Mail/Files) only** —
  no custom cloud sync or crew-broadcast networking. Intentional: this app
  is meant to be an accessory to Director's Canvas, riding its existing
  storage/sharing integrations once Phase 2 exists, rather than building a
  redundant version of them here.
- **Shot List tab is a static placeholder.** No LLM, no shot generation —
  see `ShotList/ShotListStubView.swift`.
