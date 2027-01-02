"""End-to-end runs on synthetic two-voice audio (espeak-ng), generated into a temp dir.

* test_offline_day_flow: real decode + Silero VAD + MFCC cluster diarizer, with a fake
  transcriber. Needs no model downloads, so it runs everywhere.
* test_whisper_ecapa_day (integration): faster-whisper tiny + ECAPA. Skips if the
  models can't be downloaded.
* test_pyannote_community1 (integration, gpu-optional): skips without HF_TOKEN.
"""

from __future__ import annotations

import json
import os
from datetime import datetime, timedelta, timezone

import numpy as np
import pytest

from conftest import conversation, needs_espeak, write_watch_chunks
from daybook import transcript as tx
from daybook.actions import Daybook
from daybook.diarize import ClusterDiarizer
from daybook.embedders import MfccEmbedder
from daybook.ingest import SAMPLE_RATE
from daybook.process import process_day
from daybook.transcribe import Word

DAY1 = [
    ("A", "Good morning. I watched a really long movie last night with a friend."),
    ("B", "Oh nice, which one was it? I have been looking for something new to watch."),
    ("pause", "6"),
    ("A", "It was a space movie about a crew travelling through a wormhole to find a new home."),
    ("B", "That sounds great. Was the music good? I heard the soundtrack is amazing."),
    ("A", "The music was wonderful, especially the organ during the docking scene."),
]
DAY2 = [
    ("B", "Breaking news tonight, the weather will be cold and windy across the region."),
    ("A", "Let us go for a walk to the park after lunch and then get some coffee downtown."),
    ("pause", "4"),
    ("B", "Traffic is heavy on the highway this evening, so please plan ahead."),
    ("A", "I think I will cook pasta for dinner and call my sister later tonight."),
]
START1 = datetime(2026, 12, 30, 16, 0, 0, tzinfo=timezone.utc)  # 10:00 in Chicago
START2 = datetime(2026, 12, 31, 16, 0, 0, tzinfo=timezone.utc)


class FakeTranscriber:
    """Emits a placeholder word for every loud 0.5 s of audio."""

    name = "fake"

    def transcribe(self, audio):
        words, step = [], int(0.5 * SAMPLE_RATE)
        for i in range(0, len(audio) - step, step):
            if np.sqrt(np.mean(audio[i:i + step] ** 2)) > 0.01:
                t = i / SAMPLE_RATE
                words.append(Word(t + 0.05, t + 0.45, f" w{len(words)}"))
        return words, "en"

    def close(self):
        pass


def _speaker_turns(data):
    """Collapse segments into the sequence of speakers, ignoring repeats."""
    seq = []
    for seg in data["segments"]:
        if not seq or seq[-1] != seg["speaker"]:
            seq.append(seg["speaker"])
    return seq


@needs_espeak
def test_offline_day_flow(tmp_path, cfg):
    day1 = tmp_path / "in1"
    write_watch_chunks(day1, conversation(tmp_path, DAY1), START1)
    out = process_day(day1, cfg, make_transcriber=FakeTranscriber,
                      make_diar=lambda: ClusterDiarizer(MfccEmbedder()))
    data = json.loads(out.read_text())
    assert out == cfg.home / "days" / "2026-12-30" / "transcript.json"
    assert data["schema"] == tx.SCHEMA and data["models"]["embedding_space"] == "mfcc-stats"
    assert all(f["timestamp_source"] == "filename" for f in data["files"])
    assert len(data["speakers"]) == 2, data["speakers"]
    assert _speaker_turns(data) == ["S1", "S2", "S1", "S2", "S1"]

    # Every segment links back to a real file offset, and wall time = file start + offset.
    files = {f["id"]: f for f in data["files"]}
    for seg in data["segments"]:
        f = files[seg["source"]["file"]]
        expect = datetime.fromisoformat(f["start"]) + timedelta(seconds=seg["source"]["start"])
        assert abs((datetime.fromisoformat(seg["start"]) - expect).total_seconds()) < 0.01
        assert 0 <= seg["source"]["start"] <= seg["source"]["end"] <= f["duration"] + 0.05
    assert data["segments"][0]["start"].startswith("2026-12-30T10:00:0")  # local time
    assert data["speech_seconds"] < sum(f["duration"] for f in data["files"])  # silence removed

    # Running the same day again is idempotent: same speakers, no duplicate Who's this? items.
    again = json.loads(process_day(day1, cfg, make_transcriber=FakeTranscriber,
                                   make_diar=lambda: ClusterDiarizer(MfccEmbedder())).read_text())
    assert again["segments"] == data["segments"]

    db = Daybook(cfg)
    items = db.queue.items()
    assert len(items) == 2 and all(i["samples"] for i in items.values())
    assert all(len(i["occurrences"]) == 1 for i in items.values())
    by_speaker = {i["occurrences"][0]["speaker"]: i["id"] for i in items.values()}
    db.name(by_speaker["S1"], "Alex")
    db.block(by_speaker["S2"], "tv")
    md = (cfg.home / "days" / "2026-12-30" / "transcript.md").read_text()
    assert "Alex" in md and "Unknown" not in md

    # Day 2: voice A is recognised without asking; voice B is dropped as TV.
    day2 = tmp_path / "in2"
    write_watch_chunks(day2, conversation(tmp_path, DAY2), START2)
    out2 = process_day(day2, cfg, make_transcriber=FakeTranscriber,
                       make_diar=lambda: ClusterDiarizer(MfccEmbedder()))
    data2 = json.loads(out2.read_text())
    people = {s["person"] for s in data2["segments"]}
    assert people == {"Alex"}, data2["speakers"]
    assert all(s["confidence"] >= cfg.match_confidence for s in data2["segments"])
    assert data2["dropped"]["tv_seconds"] > 5
    assert db.queue.items() == {}


def _load_or_skip(factory):
    try:
        return factory()
    except Exception as exc:  # no network / no cache
        pytest.skip(f"model unavailable here: {type(exc).__name__}: {str(exc)[:120]}")


@pytest.mark.integration
@needs_espeak
def test_whisper_ecapa_day(tmp_path, cfg):
    from daybook.embedders import EcapaEmbedder
    from daybook.transcribe import FasterWhisperTranscriber

    asr = _load_or_skip(lambda: FasterWhisperTranscriber("tiny", "cpu", "int8", language="en"))
    emb = _load_or_skip(lambda: EcapaEmbedder("cpu"))
    folder = tmp_path / "in"
    write_watch_chunks(folder, conversation(tmp_path, DAY1), START1)
    out = process_day(folder, cfg, make_transcriber=lambda: asr, make_diar=lambda: ClusterDiarizer(emb))
    data = json.loads(out.read_text())
    text = " ".join(s["text"] for s in data["segments"]).lower()
    assert "movie" in text and "music" in text
    assert len(data["speakers"]) == 2


@pytest.mark.integration
@pytest.mark.skipif(not os.environ.get("HF_TOKEN"), reason="HF_TOKEN not set (pyannote model is gated)")
@needs_espeak
def test_pyannote_community1(tmp_path, cfg):
    from daybook.diarize import PyannoteDiarizer

    diar = PyannoteDiarizer(cfg.pyannote_model, os.environ["HF_TOKEN"])
    folder = tmp_path / "in"
    write_watch_chunks(folder, conversation(tmp_path, DAY1), START1)
    out = process_day(folder, cfg, make_transcriber=FakeTranscriber, make_diar=lambda: diar)
    data = json.loads(out.read_text())
    assert data["models"]["embedding_space"] == "pyannote-community-1"
    assert len(data["speakers"]) == 2
