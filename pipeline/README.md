# Daybook pipeline (Phase 2)

Turns a folder of a day's audio (from the watch app or any recorder) into a transcript with
named speakers, entirely on your own machine. No paid APIs; nothing leaves the computer.

```
audio folder ─▶ decode (ffmpeg) ─▶ remove silence (Silero VAD) ─▶ faster-whisper (words)
             ─▶ speakers (pyannote community-1, or ECAPA + clustering) ─▶ voiceprints
             ─▶ <DAYBOOK_HOME>/days/YYYY-MM-DD/transcript.json + transcript.md
```

## Setup

- **Windows PC (RTX 2060 Super):** `powershell -ExecutionPolicy Bypass -File pipeline\scripts\setup-pc.ps1`
- **macOS / Linux (CPU):** `pipeline/scripts/setup.sh` (add `--test` to run the tests)

Then `python -m daybook doctor` (add `--full` to load whisper and pyannote once).

For pyannote, accept the terms of `pyannote/speaker-diarization-community-1` on Hugging Face and
put a read token in `HF_TOKEN` or `<DAYBOOK_HOME>/secrets.toml` (`hf_token = "hf_..."`).
Without a token the ungated ECAPA backend is used.

## Data

Everything personal lives in the data root, `DAYBOOK_HOME` (default `~/Daybook`, i.e.
`%USERPROFILE%\Daybook`), never in this repo. Point it at the NAS if you like. Optional settings
go in `<DAYBOOK_HOME>/config.toml`, using the field names in `daybook/config.py`, e.g.
`raw_audio_days = 30`, `match_confidence = 0.8`, `timezone = "America/Chicago"`.

## Commands

```
python -m daybook process <folder> [--start 2026-12-30T09:00-06:00] [--day 2026-12-30]
python -m daybook whos-this list | name <id> <person> | mark-tv <id> | never-keep <id> [--forget-voice] | clip <id>
python -m daybook people list | forget <person> [--drop-text]
python -m daybook import <folder>          # encrypt recordings into the vault, delete the plain copies
python -m daybook process --vault-day 2026-12-30   # process a day straight from the vault
python -m daybook keep --day 2026-12-30    # or --from/--to, or --file: keep past the 30 days
python -m daybook unkeep --from ... --to ...
python -m daybook vault                    # what's stored, what's kept, what expires next
python -m daybook pair CODE                # only for recordings an iPhone build before 16 locked
python -m daybook prune [--dry-run]       # Who's this? after 7 days, raw audio after 30 days (kept stays)
python -m daybook doctor [--full]
```

- **Start times:** watch files named `daybook-YYYYMMDDTHHMMSSZ-NNNN.m4a` use that UTC time, and the
  iPhone's NAS files (`2027-01-01/14-05-32_UTC-0600.m4a`) the local time and offset in the name.
  Other files use modification time minus duration. `--start` lays the files end to end.
- **Voiceprints:** naming a Who's this? voice saves it as a confirmed clip. Later days match it
  automatically; each speaker gets a confidence, and below `match_confidence` (or when two people
  are too close) the speaker stays unknown instead of guessing.
- **Who's this?** lists unknown voices with sample time ranges in the original files (no audio is
  copied). The same voice on several days is merged into one item. Ignored items are deleted
  7 days after they were added.
- **mark-tv** drops that voice's lines and drops it automatically in future. **never-keep** drops
  its lines and the Who's this? sample; by default it keeps one anonymous voice vector so future
  recordings of that voice are dropped too (`--forget-voice` discards that as well).
- **people forget** deletes the person's voiceprint and removes their name from transcripts
  (`--drop-text` deletes their lines too).
- **prune** only deletes audio under `<DAYBOOK_HOME>/audio` (or `audio_dir`) and the vault, never elsewhere,
  and never a recording marked keep.
- **Raw audio is encrypted** in `<DAYBOOK_HOME>/vault` (AES-256-GCM). The key in `keys/audio.key` is
  wrapped with Windows DPAPI, so it only opens for your Windows account on this PC. Processing decrypts into
  a temporary folder that is deleted right after. Keep `keys/` out of any backup that leaves the PC.
- **Vault on the NAS:** the iPhone uploads each recording as a plain audio file, in a folder per day
  (`2027-01-01/14-05-32_UTC-0600.m4a`), behind the NAS account's password, so it works without this PC
  and plays on any device. To transcribe, set `vault_dir = "Z:/daybook"` (the NAS share) in `config.toml`:
  nothing to pair, no key. Day context and places are plain JSON in `context/` and `places/<day>/`.
  `nas/prune_nas.py` runs the 30-day delete on the NAS itself (DSM Task Scheduler, daily).
  iPhone builds 13 to 15 locked their uploads (`.dbk2`); build 16 turns those into plain files by itself.
- **Keep marks** come from `daybook keep` or the watch's "Keep this conversation" button (15 minutes either
  side), which arrives as a small `keep-*.json` file next to the audio.

## Transcript format

`transcript.json` (schema `daybook.transcript/1`, documented in `daybook/transcript.py`): every
segment has local wall-clock `start`/`end`, `speaker` (S1, S2…), `person` or null,
`confidence`, `text`, word timings, and `source: {file, start, end}`, the seconds into the
original file. Segment ids (`f003@00012345`) come from that position, so Phase 3 can link
diary details back to the exact moment.

## Tests

`pytest` (in `pipeline/`) runs the unit tests and an offline end-to-end run on synthetic
espeak-ng voices (no model downloads). `pytest -m integration` adds whisper `tiny` + ECAPA and,
with `HF_TOKEN` set, pyannote. Tests make their own audio in temp folders; none is committed.
