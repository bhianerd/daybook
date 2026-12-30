"""Turn a folder of a day's audio into transcript.json / transcript.md.

Stages run one at a time so only one model holds GPU memory at once:
  decode + VAD (CPU) -> ASR (whisper) -> free -> diarization -> free -> identify voices.
"""

from __future__ import annotations

import logging
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime, timezone, tzinfo
from pathlib import Path
from zoneinfo import ZoneInfo

import numpy as np

from . import transcript as tx
from .align import Segment, assign_speakers, build_segments
from .config import Config
from .diarize import Diarization, Diarizer, cluster_embeddings, make_diarizer
from .embedders import Calibration
from .ingest import SAMPLE_RATE, AudioFile, decode, discover
from .store import Store, l2_normalize
from .timeline import Session, build_sessions
from .transcribe import FasterWhisperTranscriber, Transcriber, Word
from .vad import speech_spans
from .voiceprints import VoiceprintStore
from .whos_this import WhosThis

log = logging.getLogger("daybook")


@dataclass
class DaySpeaker:
    id: str  # "S1", "S2", ... in order of first appearance
    embedding: np.ndarray | None
    seconds: float
    status: str = "unknown"  # known | unknown | tv | never_keep
    person: str | None = None
    person_id: str | None = None
    confidence: float | None = None
    whos_this: str | None = None
    suggestion: dict | None = None


def local_tz(name: str | None) -> tzinfo:
    if name:
        return ZoneInfo(name)
    return datetime.now().astimezone().tzinfo or timezone.utc


def link_sessions(diars: list[Diarization], cal: Calibration) -> tuple[dict[tuple[int, str], str], list[DaySpeaker]]:
    """Merge session-local speakers into day speakers by clustering their embeddings."""
    keys, embs, secs, first = [], [], [], {}
    loose: list[tuple[int, str]] = []
    for si, d in enumerate(diars):
        seconds = d.speech_seconds()
        for t in d.turns:
            first.setdefault((si, t.speaker), (si, t.start))
        for label in seconds:
            if label in d.embeddings:
                keys.append((si, label))
                embs.append(d.embeddings[label])
                secs.append(seconds[label])
            else:
                loose.append((si, label))
    groups: dict[int, list[int]] = {}
    if embs:
        labels = cluster_embeddings(np.stack(embs), cal.merge_similarity)
        for i, lab in enumerate(labels):
            groups.setdefault(int(lab), []).append(i)
    clusters = [[keys[i] for i in idx] for idx in groups.values()] + [[k] for k in loose]
    clusters.sort(key=lambda ks: min(first.get(k, (1 << 30, 0.0)) for k in ks))
    mapping: dict[tuple[int, str], str] = {}
    speakers: list[DaySpeaker] = []
    index = {k: i for i, k in enumerate(keys)}
    for n, ks in enumerate(clusters, start=1):
        sid = f"S{n}"
        vecs = [(embs[index[k]], secs[index[k]]) for k in ks if k in index]
        emb = l2_normalize(sum(v * max(s, 0.1) for v, s in vecs)) if vecs else None
        total = sum(diars[si].speech_seconds().get(lab, 0.0) for si, lab in ks)
        speakers.append(DaySpeaker(sid, emb, round(total, 1)))
        for k in ks:
            mapping[k] = sid
    return mapping, speakers


def identify(speakers: list[DaySpeaker], space: str, cal: Calibration, cfg: Config,
             people: VoiceprintStore) -> None:
    """Decide for each day speaker: a known person, a blocked voice, or unknown. Never guesses."""
    for sp in speakers:
        if sp.embedding is None:
            continue
        m = people.match(sp.embedding, space, cal, cfg.match_confidence, cfg.ambiguity_margin)
        kind, bsim = people.blocked_match(sp.embedding, space, cal)
        if kind and cal.confidence(bsim) >= cfg.block_confidence and bsim >= m.similarity - cfg.ambiguity_margin:
            sp.status = kind
            continue
        if m.person_id:
            sp.status, sp.person, sp.person_id, sp.confidence = "known", m.name, m.person_id, m.confidence
        elif m.best_name and m.confidence >= cfg.suggest_confidence:
            sp.suggestion = {"person": m.best_name, "confidence": m.confidence}


def pick_samples(segments: list[Segment], speaker: str, files: dict[str, AudioFile], day: str,
                 n: int = 3, max_len: float = 10.0) -> list[dict]:
    mine = sorted((s for s in segments if s.speaker == speaker), key=lambda s: s.end - s.start, reverse=True)[:n]
    return [{
        "day": day, "file": files[s.file_id].path.name, "path": str(files[s.file_id].path),
        "start": round(s.start, 2), "end": round(min(s.end, s.start + max_len), 2),
        "wall_start": s.wall_start.isoformat(timespec="seconds"), "snippet": s.text[:80],
    } for s in mine]


def process_day(
    folder: Path,
    cfg: Config,
    *,
    start_override: datetime | None = None,
    day: str | None = None,
    make_transcriber: Callable[[], Transcriber] | None = None,
    make_diar: Callable[[], Diarizer] | None = None,
) -> Path:
    folder = Path(folder)
    repo = Path(__file__).resolve().parents[2]
    if (repo / ".git").exists() and cfg.home.resolve().is_relative_to(repo):
        raise SystemExit(f"Data root {cfg.home} is inside the code repo; set DAYBOOK_HOME elsewhere.")
    tz = local_tz(cfg.timezone)
    store = Store(cfg.home)
    people = VoiceprintStore(store.voiceprints_dir, cfg.max_clips_per_person)
    queue = WhosThis(store.whos_this_dir)

    files = discover(folder, start_override)
    if not files:
        raise SystemExit(f"No audio files found in {folder}")
    by_id = {f.file_id: f for f in files}
    day = day or files[0].start.astimezone(tz).date().isoformat()
    log.info("%d files for %s", len(files), day)

    # Reprocessing a day renumbers its speakers: drop stale Who's this? references first.
    queue.forget_day(day)

    # 1. Decode and remove silence, keeping only speech samples in memory.
    speech: dict[str, list[tuple[float, float]]] = {}
    clips: dict[tuple[str, float, float], np.ndarray] = {}
    for f in files:
        audio = decode(f.path)
        spans = speech_spans(audio, cfg.vad_threshold, cfg.min_silence_ms, cfg.speech_pad_ms)
        speech[f.file_id] = spans
        for s, e in spans:
            clips[(f.file_id, s, e)] = audio[int(round(s * SAMPLE_RATE)):int(round(e * SAMPLE_RATE))]
    sessions = build_sessions(files, speech, cfg.session_minutes * 60, lambda fid, s, e: clips[(fid, s, e)])
    clips.clear()
    total_speech = sum(s.duration for s in sessions)
    log.info("%.0f s of speech in %d session(s)", total_speech, len(sessions))

    # 2. Speech recognition, then free the model.
    words: list[list[Word]] = []
    asr_name, languages = "none", []
    if sessions:
        transcriber = (make_transcriber or (lambda: FasterWhisperTranscriber(
            cfg.asr_model, cfg.device, cfg.compute_type, cfg.language, cfg.beam_size)))()
        asr_name = transcriber.name
        try:
            for s in sessions:
                w, lang = transcriber.transcribe(s.audio)
                words.append(w)
                languages.append(lang)
        finally:
            transcriber.close()

    # 3. Speaker diarization, then free the model.
    diarizer = (make_diar or (lambda: make_diarizer(
        cfg.diarizer, embedder=cfg.embedder, model=cfg.pyannote_model, token=cfg.hf_token(), device=cfg.device)))()
    try:
        diars = [diarizer.diarize(s) for s in sessions]
    finally:
        diarizer.close()
    cal = diarizer.calibration

    # 4. Day speakers and identities.
    mapping, speakers = link_sessions(diars, cal)
    identify(speakers, diarizer.space, cal, cfg, people)

    # 5. Segments.
    segments: list[Segment] = []
    for si, (s, w, d) in enumerate(zip(sessions, words, diars)):
        local = assign_speakers(w, d.turns)
        day_ids = [mapping.get((si, lab)) if lab else None for lab in local]
        segments += build_segments(s, w, day_ids)
    segments.sort(key=lambda g: g.wall_start)

    # 6. Who's this? (unknown voices with enough speech), and blocked voices dropped.
    by_speaker = {sp.id: sp for sp in speakers}
    for sp in speakers:
        if sp.status == "unknown" and sp.embedding is not None and sp.seconds >= cfg.min_speaker_seconds:
            sp.whos_this = queue.add_or_merge(
                day=day, speaker=sp.id, space=diarizer.space, embedding=sp.embedding, cal=cal,
                seconds=sp.seconds, samples=pick_samples(segments, sp.id, by_id, day), suggestion=sp.suggestion)
        if sp.status == "known" and sp.person_id:
            people.touch_matched(sp.person_id, day)
    dropped = {"tv_seconds": 0.0, "never_keep_seconds": 0.0}
    kept = []
    for g in segments:
        sp = by_speaker.get(g.speaker) if g.speaker else None
        if sp and sp.status in ("tv", "never_keep"):
            dropped[f"{sp.status}_seconds"] += g.end - g.start
        else:
            kept.append(g)

    data = {
        "schema": tx.SCHEMA,
        "day": day,
        "timezone": str(getattr(tz, "key", tz)),
        "generated_at": datetime.now(tz).isoformat(timespec="seconds"),
        "source_dir": str(folder.resolve()),
        "models": {"asr": asr_name, "diarizer": diarizer.name, "embedding_space": diarizer.space,
                   "languages": sorted({x for x in languages if x})},
        "files": [{
            "id": f.file_id, "name": f.path.name,
            "start": f.start.astimezone(tz).isoformat(timespec="milliseconds"),
            "end": f.end.astimezone(tz).isoformat(timespec="milliseconds"),
            "duration": round(f.duration, 3), "timestamp_source": f.timestamp_source,
        } for f in files],
        "speech_seconds": round(total_speech, 1),
        "speakers": {sp.id: {
            "status": sp.status,
            "person": sp.person, "confidence": sp.confidence, "speech_seconds": sp.seconds,
            "whos_this": sp.whos_this,
        } for sp in speakers if sp.status in ("known", "unknown")},
        "segments": [{
            "id": tx.segment_id(g.file_id, g.start),
            "start": g.wall_start.astimezone(tz).isoformat(timespec="milliseconds"),
            "end": g.wall_end.astimezone(tz).isoformat(timespec="milliseconds"),
            "speaker": g.speaker,
            "person": by_speaker[g.speaker].person if g.speaker in by_speaker else None,
            "confidence": by_speaker[g.speaker].confidence if g.speaker in by_speaker else None,
            "text": g.text,
            "source": {"file": g.file_id, "start": round(g.start, 3), "end": round(g.end, 3)},
            "words": [{"text": w.text, "start": w.start, "end": w.end, "prob": w.prob} for w in g.words],
        } for g in kept],
        "dropped": {k: round(v, 1) for k, v in dropped.items()},
    }
    out = store.transcript_path(day)
    tx.save(out, data)
    return out
