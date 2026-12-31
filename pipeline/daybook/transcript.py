"""transcript.json (for Phase 3 and apps) and transcript.md (for reading).

Schema ``daybook.transcript/1``:

    day, timezone, generated_at, source_dir, models{asr, diarizer, embedding_space}
    files[]:    {id, name, start, end, duration, timestamp_source}
    speakers{}: S1 -> {status: known|unknown, person, confidence, speech_seconds, whos_this}
    segments[]: {id, start, end, speaker, person, confidence, text,
                 source: {file, start, end},  # seconds into files[].name: a stable link target
                 words: [{text, start, end, prob}]}  # word times are seconds into the same file
    dropped:    {tv_seconds, never_keep_seconds}

Wall-clock times are ISO 8601 with the local UTC offset. Segment ids ("<file id>@<ms>")
are derived from source position, so they stay stable when names change.
"""

from __future__ import annotations

from datetime import datetime
from pathlib import Path

from .store import read_json, write_json, write_text

SCHEMA = "daybook.transcript/1"


def load(path: Path) -> dict:
    data = read_json(path)
    if not data or data.get("schema") != SCHEMA:
        raise ValueError(f"{path} is not a {SCHEMA} transcript")
    return data


def save(path: Path, data: dict) -> None:
    write_json(path, data)
    write_text(path.with_suffix(".md"), render_markdown(data))


def segment_id(file_id: str, start: float) -> str:
    return f"{file_id}@{int(round(start * 1000)):08d}"


def set_speaker(data: dict, speaker: str, *, person: str | None, confidence: float | None,
                status: str, whos_this: str | None = None) -> int:
    """Update one day-speaker everywhere in a transcript. Returns segments touched."""
    info = data["speakers"].setdefault(speaker, {"speech_seconds": 0.0})
    info.update({"status": status, "person": person, "confidence": confidence, "whos_this": whos_this})
    n = 0
    for seg in data["segments"]:
        if seg["speaker"] == speaker:
            seg["person"], seg["confidence"] = person, confidence
            n += 1
    return n


def drop_speaker(data: dict, speaker: str, kind: str) -> float:
    """Remove a speaker's text (kind: tv | never_keep). Returns seconds dropped."""
    kept, seconds = [], 0.0
    for seg in data["segments"]:
        if seg["speaker"] == speaker:
            seconds += seg["source"]["end"] - seg["source"]["start"]
        else:
            kept.append(seg)
    data["segments"] = kept
    data["speakers"].pop(speaker, None)
    key = f"{kind}_seconds"
    data.setdefault("dropped", {}).setdefault(key, 0.0)
    data["dropped"][key] = round(data["dropped"][key] + seconds, 1)
    return seconds


def forget_person(data: dict, person: str, drop_text: bool) -> int:
    """Remove a person's name (and optionally their words) from a transcript."""
    hits = [s for s, info in data["speakers"].items() if (info.get("person") or "").casefold() == person.casefold()]
    for spk in hits:
        if drop_text:
            drop_speaker(data, spk, "forgotten")
        else:
            set_speaker(data, spk, person=None, confidence=None, status="unknown")
    return len(hits)


def _label(seg: dict) -> str:
    if seg.get("person"):
        return seg["person"]
    return f"Unknown {seg['speaker']}" if seg.get("speaker") else "Unknown"


def _photo_runs(times: list[str]) -> list[str]:
    """Groups photo times ("HH:MM", sorted) into runs no more than 20 minutes apart."""
    def mins(t: str) -> int:
        h, m = t.split(":")
        return int(h) * 60 + int(m)

    runs: list[list[str]] = []
    for t in times:
        if runs and mins(t) - mins(runs[-1][-1]) <= 20:
            runs[-1].append(t)
        else:
            runs.append([t])
    return [r[0] if len(r) == 1 else f"{r[0]}–{r[-1]} ({len(r)})" for r in runs]


def render_markdown(data: dict) -> str:
    files = {f["id"]: f["name"] for f in data["files"]}
    lines = [f"# Transcript — {data['day']}", "",
             f"_Local time ({data['timezone']}). Generated {data['generated_at']} by "
             f"{data['models']['asr']} + {data['models']['diarizer']}._", ""]
    names = []
    for spk, info in sorted(data["speakers"].items()):
        who = info.get("person") or "unknown"
        conf = f" {info['confidence']:.2f}" if info.get("confidence") is not None else ""
        extra = f", Who's this? `{info['whos_this']}`" if info.get("whos_this") else ""
        names.append(f"{spk} = {who}{conf} ({info.get('speech_seconds', 0):.0f}s{extra})")
    if names:
        lines += ["Speakers: " + "; ".join(names), ""]
    dropped = {k: v for k, v in data.get("dropped", {}).items() if v}
    if dropped:
        lines += ["Dropped: " + ", ".join(f"{k.replace('_seconds', '')} {v:.0f}s" for k, v in dropped.items()), ""]
    context_lines = []
    for e in data.get("calendar") or []:
        when = "all day" if e.get("all_day") else f"{e['local_from']}–{e['local_to']}"
        context_lines.append(f"- Calendar {when} · {e.get('title') or 'Event'}" + (f" ({e['location']})" if e.get("location") else ""))
    for w in data.get("workouts") or []:
        context_lines.append(f"- Workout {w['local_from']} · {w.get('type', 'Workout')}, {w.get('minutes', '?')} min")
    photos = data.get("photo_times") or []
    if photos:
        context_lines.append(f"- {len(photos)} photo(s): " + ", ".join(_photo_runs(photos)))
    if context_lines:
        lines += ["## Day", "", *context_lines, ""]
    places = data.get("places") or []
    if places:
        lines += ["## Places", ""]
        for v in places:
            when = v.get("local_from", "?") + (f"–{v['local_to']}" if v.get("local_to") else ", still there")
            where = v.get("name") or "Unnamed place"
            if v.get("address") and v.get("address") != where:
                where += f", {v['address']}"
            lines.append(f"- {when} · {where}")
        lines += ["", "## Conversations", ""]
    prev = None
    for seg in data["segments"]:
        t = datetime.fromisoformat(seg["start"]).strftime("%H:%M:%S")
        label = _label(seg)
        ref = f"`{files.get(seg['source']['file'], seg['source']['file'])} @ {seg['source']['start']:.1f}s`"
        if label != prev:
            if lines[-1] != "":
                lines.append("")
            conf = f" ({seg['confidence']:.2f})" if seg.get("confidence") is not None and seg.get("person") else ""
            lines.append(f"**{t} · {label}**{conf}")
        if seg.get("english"):
            lines.append(f"{seg['english']}  <sub>{t} {ref} · translated from Telugu</sub>")
            lines.append(f"> {seg['text']}")
        elif seg.get("language", "en") != "en":
            lines.append(f"{seg['text']}  <sub>{t} {ref} · Telugu, not translated</sub>")
        else:
            lines.append(f"{seg['text']}  <sub>{t} {ref}</sub>")
        prev = label
    return "\n".join(lines).rstrip() + "\n"
