# Daybook

Daybook records your day on an Apple Watch (or any recorder), and a pipeline on your own PC uses
your short journal lines to turn the audio into a richer diary. Your lines stay the source of
truth; audio only adds detail under them. Audio, transcripts and voiceprints never leave your
own devices.

| Part | Where | Status |
|---|---|---|
| Watch recorder + iPhone companion | `Watch/`, `Phone/`, `Core/` | Phase 1: battery-test build |
| PC pipeline (faster-whisper, pyannote, voiceprints) | `pipeline/` | Phase 2 |
| Journal matching | | Phase 3 |

## The watch app (Phase 1)
- Big Start/Pause button, a red REC indicator and timer. watchOS also shows its own orange mic icon.
- **Speech only** (default): the mic stays on, but only stretches with speech (plus 2 s before
  and 8 s after) are encoded and saved. **All audio** saves everything.
- Audio is held in memory and written as AAC, 16 kHz mono, about 24 kbps, every 90 s by default
  (30 to 120 s in Settings). A crash loses at most one batch.
- Chunks are named `daybook-YYYYMMDDTHHMMSSZ-NNNN.m4a` (UTC start), which the pipeline reads.
- Sends audio and the test log to the iPhone only while the watch is on its charger.
- Logs battery %, Low Power Mode, gaps, interruptions and every resume attempt to a JSON Lines
  log with no audio or words in it. See [docs/BATTERY_TEST.md](docs/BATTERY_TEST.md).
- Delete the last 10 minutes or everything, from the watch.

## Building
- `scripts/test.sh`: unit tests for the shared logic (runs on Linux too).
- `scripts/gen.sh`: makes `Daybook.xcodeproj` from `project.yml` with XcodeGen.
- `scripts/release.sh`: the one-line TestFlight release, from the Mac (`--cloud` for GitHub's Mac).
- CI: `Core tests` on every push; `Watch app` (build + scripted simulator run with a fake mic) on PRs.

Never commit audio, transcripts, voiceprints, names or keys: `.gitignore` keeps them out.
