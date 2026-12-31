"""Telugu tagging and the Codex polish step, with a fake Codex (synthetic text only)."""

import json

from daybook.polish import build_prompt, detect_language, polish
from daybook.transcript import render_markdown

TE = "\u0c28\u0c2e\u0c38\u0c4d\u0c15\u0c3e\u0c30\u0c02"  # a Telugu greeting


def _data():
    return {"day": "2027-01-01", "timezone": "UTC", "generated_at": "x", "models": {"asr": "a", "diarizer": "d"},
            "speakers": {}, "files": [{"id": "f1", "name": "a.m4a"}],
            "segments": [
                {"id": "s1", "start": "2027-01-01T10:00:00+00:00", "speaker": "S1", "text": "Morning, how was the drive?",
                 "source": {"file": "f1", "start": 0.0, "end": 2.0}},
                {"id": "s2", "start": "2027-01-01T10:00:03+00:00", "speaker": "S2", "text": f"{TE} traffic chala undi",
                 "source": {"file": "f1", "start": 3.0, "end": 5.0}},
                {"id": "s3", "start": "2027-01-01T10:00:06+00:00", "speaker": "S1", "text": "Okay.",
                 "source": {"file": "f1", "start": 6.0, "end": 7.0}},
                {"id": "s4", "start": "2027-01-01T11:00:00+00:00", "speaker": "S1", "text": "Unrelated later talk.",
                 "source": {"file": "f1", "start": 60.0, "end": 61.0}},
            ]}


def test_detects_telugu_and_mixed():
    assert detect_language("hello there") == "en"
    assert detect_language(TE) == "te"
    assert detect_language(f"{TE} okay fine") == "te+en"


def test_prompt_sends_only_telugu_and_neighbours():
    data = _data()
    polish(data, mode="off")
    prompt, wanted = build_prompt(data)
    assert wanted == ["s2"]
    assert "Unrelated later talk" not in prompt
    assert "Morning, how was the drive?" in prompt and "Okay." in prompt


def test_codex_answer_is_applied_and_rendered():
    data = _data()
    seen = {}

    def fake(prompt, command):
        seen["prompt"] = prompt
        return 'Sure:\n{"s2": "Hello, the traffic was really bad.", "s4": "should be ignored"}'

    summary = polish(data, mode="codex", runner=fake)
    assert summary == {"telugu_segments": 1, "translated": 1, "by": "codex"}
    assert data["segments"][1]["english"] == "Hello, the traffic was really bad."
    assert "english" not in data["segments"][3]
    md = render_markdown(data)
    assert "Hello, the traffic was really bad.  <sub>" in md and "translated from Telugu" in md


def test_without_codex_telugu_is_kept_and_marked():
    data = _data()
    summary = polish(data, mode="codex", runner=lambda p, c: None)
    assert summary["translated"] == 0 and summary["by"] is None
    assert "Telugu, not translated" in render_markdown(data)


def test_english_only_day_sends_nothing():
    data = _data()
    data["segments"] = [data["segments"][0]]
    called = []
    polish(data, mode="codex", runner=lambda p, c: called.append(p))
    assert called == []
