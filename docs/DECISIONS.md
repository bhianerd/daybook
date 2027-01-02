# Decisions

Short records of choices and why. Newest at the bottom of each section.

## Phase 2: PC pipeline (2026-12-30)

### Speech recognition: faster-whisper `large-v3-turbo`, `int8_float16` on CUDA
- Runs locally under the MIT license, gives word timestamps, and bundles Silero VAD, so one
  package covers transcription and silence removal.
- `large-v3-turbo` keeps large-v3's multilingual encoder with a 4-layer decoder: close to
  large-v3 accuracy at several times the speed. `distil-large-v3` is English-only, and
  conversations with friends and family may not be.
- `int8_float16` (int8 weights, fp16 compute) works on Turing (RTX 2060 Super is compute
  capability 7.5) and roughly halves memory against fp16.
- CPU fallback (Mac or no GPU): `small` with `int8`. Override with `asr_model`.
- Whisper runs with `vad_filter=False` and `condition_on_previous_text=False`. Silence is removed
  first, so times stay 1:1 with our own map. Speech glued from different moments shouldn't
  condition the next window, which also reduces repetition loops.

### VRAM budget (8 GB): one model on the GPU at a time
| Stage | Rough peak VRAM |
|---|---|
| faster-whisper large-v3-turbo, int8_float16, beam 5 | about 2 GB |
| pyannote community-1 (segmentation + WeSpeaker ResNet34 embeddings) | about 1–2 GB |
| ECAPA embeddings (fallback backend) | under 1 GB |

Stages run one after another (ASR, then free, then diarization, then free), and speech is
processed in blocks of at most 30 minutes (`session_minutes`). The peak is about one model plus
one block, which leaves several GB free for the desktop and the driver. These numbers are
estimates from model sizes and aren't measured on the 2060 yet: `daybook doctor --full` and the
first real day will confirm them. If memory is tight, lower `beam_size` or `session_minutes`, or
use `asr_model = "medium"`.

### Speaker separation: pyannote `speaker-diarization-community-1`, with an ungated fallback
- Community-1 is pyannote 4's open pipeline. It returns an *exclusive* diarization (no
  overlapping turns), which makes word-to-speaker assignment clean, and one embedding per
  speaker, which we reuse as voiceprints. Its weights are gated on Hugging Face (free; accept the
  terms once), so the token stays outside the repo (`HF_TOKEN` or `<DAYBOOK_HOME>/secrets.toml`).
- Fallback `cluster` backend: SpeechBrain ECAPA-TDNN (`speechbrain/spkrec-ecapa-voxceleb`, not
  gated) on 1.5 s sliding windows, then average-linkage clustering on cosine distance. It's
  weaker on overlapping speech but needs no gated model. `auto` chooses pyannote when a token
  exists.
- An `mfcc` embedder exists only so the whole pipeline can be tested offline. It isn't for real
  days.
- Word-to-speaker assignment borrows WhisperX's rule: the largest time overlap wins, with the
  nearest turn within 1 s as the fallback. We don't depend on WhisperX itself: it pins its own
  faster-whisper and pyannote versions, which would tie our upgrades to its releases, and its
  separate alignment model would add another GPU stage. Not adopted yet: NeMo
  Sortformer (heavy dependencies, a limit on speaker count) and newer pyannote-derived research
  models. The backend interface (`diarize.Diarizer`) keeps them easy to try.
- pyannote 4 reads files through torchcodec, which needs FFmpeg DLLs on Windows. We always pass
  in-memory waveforms, so its torchcodec warning at import is harmless.

### Speakers across a whole day
Each block is diarized separately. Then the per-block speakers are clustered again on their
embeddings (`merge_similarity`) into day speakers S1, S2… in order of first appearance. This
keeps memory bounded for a 6+ hour day while giving one id per voice per day.

### Voiceprints and confidence
- A person is a capped set (50) of **confirmed** clip embeddings per embedding space, and their
  centroid. Clips are added only when you name a voice, never from automatic matches, so a
  wrong match can't slowly corrupt a voiceprint.
- Score = max(cosine to the centroid, mean cosine to the 3 closest clips). Confidence =
  logistic(scale × (score − midpoint)), with starting constants per embedding space
  (`embedders.CALIBRATIONS`). These are "calibrated-ish" defaults that need tuning on real
  days. The Who's this? suggestions ("maybe Alex? 0.62") are the feedback loop for that.
- A match is accepted only if confidence ≥ `match_confidence` (0.80) **and** the best person
  beats the runner-up by `ambiguity_margin` (0.05 cosine). Otherwise the speaker is unknown.
  Speakers are never guessed.
- Embedding spaces never mix: pyannote and ECAPA voiceprints are stored separately. If you switch
  backends, voices need naming again in the new space.

### Who's this?, TV and never-keep
- An unknown voice with at least `min_speaker_seconds` (3 s) of speech becomes an item: one
  embedding, where it was heard, and up to 5 sample *time ranges* in the original files.
  Nothing is copied; `whos-this clip` cuts a WAV into the data root on demand.
- If a new unknown voice matches a pending item, it merges into that item, so the list doesn't
  grow every day. Naming one item also resolves other pending items that now match that person
  confidently.
- Expiry: 7 days after the item was **first added**, whether or not the voice comes back.
  A voice that reappears after expiry is simply added again.
- Blocked voices (TV / never-keep) are dropped at a lower bar (`block_confidence` 0.5), because
  for privacy a false drop is cheaper than a false keep.
- **Never-keep is a trade-off.** The request was both to delete the stored embedding and to
  drop future matches automatically. The second needs *some* vector of the voice. Default: we
  delete the item's embedding, samples and transcript lines, and keep one anonymous vector (no
  name, no clips, no link to a day) in `voiceprints/blocked/`. `--forget-voice` keeps nothing,
  and future recordings of that voice then come back as unknown.

### Time mapping and start times
- The watch filename's UTC time is authoritative. For other recorders we use the file's mtime
  **minus its duration**, since most recorders write until the end, so mtime is the end time.
  `--start` overrides both and lays the files end to end.
- After silence removal every piece of speech keeps (file, offset in file, wall-clock start).
  Segments never cross a file boundary or a removed gap over 1.5 s. So
  `segment.source = {file, start, end}` is always a real place in a real file, and the segment
  id (`<file>@<ms>`) is stable for Phase 3 links.

### Privacy guards
- The data root defaults to outside the repo. `process` refuses to write inside the code repo,
  and `doctor` flags a data root inside any git repo. `.gitignore` excludes audio, `.npy`/`.npz`,
  transcripts, `.env` and secrets files.
- Tests synthesize their own audio with espeak-ng into temp folders and use placeholder names.
- Raw audio under `<DAYBOOK_HOME>/audio` is pruned after 30 days (`raw_audio_days`, 0 = keep).
  Transcripts and voiceprints are kept until deleted.

### Dependency pins
`requirements.in` holds the top-level pins (torch/torchaudio 2.8.0, torchcodec 0.7.0,
faster-whisper 1.2.1, pyannote.audio 4.2.0, SpeechBrain 1.1.2). `requirements-pc.txt` is the full
Windows lock compiled from it. PyTorch comes from the `cu128` index, which supports Turing GPUs.
CTranslate2 4.5+ is built for cuBLAS 12 and cuDNN 9; we load them from `torch\lib` (or from the
`nvidia-*-cu12` wheels), so no system CUDA toolkit or PATH edits are needed. The resolved
CTranslate2 (4.9.5) hasn't been run on a GPU here. If `doctor --full` fails to load a CUDA DLL,
pin `ctranslate2` to the release matching the installed CUDA libraries.

## Raw audio: encrypted on the PC for 30 days, "keep" marks skip the delete (Dec 31, 2026)
Abs first chose deleting audio after transcribing, then changed it to keeping 30 days. Raw audio is imported
into an encrypted vault (AES-256-GCM via `cryptography`, file name bound in so swapped files fail). The key is
wrapped with Windows DPAPI instead of a password, so nothing has to be typed each night and a copied folder or
NAS backup is unreadable elsewhere. `prune` deletes vault recordings older than 30 days unless a keep window
(from the PC or the watch button) or a per-file keep covers them. Transcripts aren't encrypted here; that's a
separate choice if he wants it.

## Raw audio goes from the iPhone straight to the NAS, sealed to the PC's key (Dec 31, 2026)
Abs asked for audio to go to his Synology NAS instead of the PC. The iPhone uploads each recording over
WebDAV (Tailscale) while charging, sealed to the PC's X25519 public key (CryptoKit on the phone, `cryptography`
on the PC). A Synology encrypted shared folder only protects the disk while it's unmounted, so it was not
enough on its own: with sealing, the NAS, the network and anyone with NAS access see only ciphertext, and the
phone needs only the public key, which it fetches from the vault. The PC reads the share to transcribe, since
the NAS can't run Whisper. The 30-day delete runs on the NAS from a stdlib script driven by file names and keep
marks (no key needed), and the PC's `prune` does the same when it runs.

## Places in the day log

The iPhone logs visits (Core Location's visit monitoring, which costs little battery) with a place name from Apple's reverse geocoder, seals each one to this PC's key like audio, and uploads it to `places/<day>/place-<time>Z.json.dbk2` on the NAS. `daybook process --vault-day` adds a Places section to transcript.md. Place files are deleted after the same 30 days as raw audio, by the PC and by `prune_nas.py`; keep marks don't apply to them. Synthetic places only in tests.

## Telugu with family: local transcription, Codex translation (Abs's pick)

Whisper detects the language per 30-second window (`multilingual=True`), so English and Telugu in one conversation both get transcribed, Telugu in Telugu script. Segments with Telugu letters are tagged `te` or `te+en`. Whisper's Telugu is rough (a low-resource language for it, worse on the turbo model), and Codex or another text model can't recover words the transcript got wrong, but it does turn a rough mixed transcript into a much better English diary line. Abs chose Codex for that (Dec 31; he confirmed after being told the transcript text leaves the PC). So `daybook process` and `daybook polish DAY` send only the Telugu segments' text, with one neighbouring line each side for context, to the Codex CLI on the PC (his own plan, read-only sandbox, no API key). No audio, voiceprints or keys go out. Without Codex, or with `polish: off`, nothing is sent and Telugu stays marked "not translated". AI4Bharat's Telugu models (IndicConformer, IndicTrans2) are free and local but handle Telugu-only speech, not mid-sentence switching, and need NeMo; worth a comparison once there's real audio to test on, which this repo never stores.

## Day context: calendar, workouts, photo times

The iPhone writes one `context-YYYY-MM-DD.json` a day (calendar event titles and times, workout types and lengths, and photo creation times, never the photos), sealed to this PC's key and uploaded to `context/` on the NAS. `daybook process --vault-day` adds a Day section to transcript.md. Context files expire with the audio, on the PC and in `prune_nas.py`. Text messages aren't collected here: Abs's Notion journal already includes his iMessages.

## The iPhone makes the recording key; the PC pairs later (Jan 2027)

Abs wants the NAS to work on its own, without his PC. The iPhone now makes the X25519 key itself, keeps the private half as a synchronizable keychain item (iCloud Keychain, end-to-end encrypted, so it survives a lost or replaced iPhone when iCloud Keychain is on) and seals every upload to it. The PC gets the key once with `daybook pair CODE`: the iPhone writes the key to the NAS locked with a one-time 100-bit code (PBKDF2-SHA256, 600,000 rounds, then AES-256-GCM), the PC opens it, keeps the key with DPAPI and deletes the file. An older PC key in keys/ is kept aside as `.replaced-<time>`, not overwritten. `daybook keys` stays for older setups only.


## Plain audio on the NAS, no recording key (Jan 2, 2027)

Abs said he doesn't care much about security and asked whether the key is needed. It isn't: the daybook folder is already behind his NAS account, and the key added a backup risk (lose the iPhone's key, lose the audio) and a pairing step for the PC. From iPhone build 16, recordings go up as plain m4a files named for when they start, `2027-01-01/14-05-32_UTC-0600.m4a` (local day folder, local time, UTC offset so the time is exact anywhere), with plain day context and places JSON. The pipeline reads them with no key: each plain recording is known inside the vault by the watch-style name built from its start (`daybook-20270101T200532Z-0000.m4a`), so transcripts, `daybook keep --file` and the 30-day delete (vault and `nas/prune_nas.py`) work as before. Locked files from builds 13 to 15 are converted on the iPhone: upload the plain copy, check its size, then remove the locked one; a file that won't open is left alone and the key stays until none are left. The encrypted formats are still read, for audio imported on the PC.
