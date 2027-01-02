import os
from datetime import datetime, timedelta, timezone

import numpy as np

from daybook.actions import expired_audio
from daybook.diarize import Diarization, Turn, cluster_embeddings, windows_to_turns
from daybook.embedders import Calibration
from daybook.process import link_sessions
from daybook.store import l2_normalize

CAL = Calibration(midpoint=0.5, scale=10, merge_similarity=0.7, window_similarity=0.7)


def test_cluster_embeddings_groups_by_voice():
    rng = np.random.default_rng(0)
    a, b = rng.standard_normal(32), rng.standard_normal(32)
    emb = l2_normalize(np.stack([a, a + 0.1 * rng.standard_normal(32), b, a, b + 0.1 * rng.standard_normal(32)]))
    assert cluster_embeddings(emb, 0.7).tolist() == [0, 0, 1, 0, 1]
    assert cluster_embeddings(emb[:1], 0.7).tolist() == [0]


def test_windows_to_turns_merges_runs_within_pieces():
    spans = [(0.0, 1.5), (0.75, 2.25), (1.5, 3.0), (5.0, 6.0)]
    turns = windows_to_turns(spans, np.array([0, 0, 1, 1]), [(0.0, 3.0), (5.0, 6.0)])
    assert [(t.speaker, round(t.start, 3), round(t.end, 3)) for t in turns] == [
        ("L0", 0.0, 1.875), ("L1", 1.875, 3.0), ("L1", 5.0, 6.0)]


def test_link_sessions_unifies_speakers_across_sessions():
    rng = np.random.default_rng(2)
    a, b = l2_normalize(rng.standard_normal(16)), l2_normalize(rng.standard_normal(16))
    d0 = Diarization([Turn(0, 5, "X"), Turn(5, 7, "Y")], {"X": a, "Y": b})
    d1 = Diarization([Turn(0, 3, "Q"), Turn(3, 9, "R"), Turn(9, 10, "Z")], {"Q": b, "R": l2_normalize(a + 0.05 * b)})
    mapping, speakers = link_sessions([d0, d1], CAL)
    assert mapping[(0, "X")] == mapping[(1, "R")] == "S1"
    assert mapping[(0, "Y")] == mapping[(1, "Q")] == "S2"
    assert mapping[(1, "Z")] == "S3" and speakers[2].embedding is None  # no embedding -> stays unknown
    assert speakers[0].seconds == 11.0


def test_expired_audio_only_under_root(tmp_path):
    now = datetime(2026, 12, 30, tzinfo=timezone.utc)
    root = tmp_path / "audio"
    (root / "2026-11").mkdir(parents=True)
    old_named = root / "2026-11" / "daybook-20261120T100000Z-0001.m4a"
    new_named = root / "daybook-20261225T100000Z-0001.m4a"
    old_mtime = root / "memo.mp3"
    keep_txt = root / "notes.txt"
    outside = tmp_path / "elsewhere.m4a"
    for p in (old_named, new_named, old_mtime, keep_txt, outside):
        p.write_bytes(b"x")
    t = (now - timedelta(days=31)).timestamp()
    for p in (old_mtime, keep_txt, outside, new_named):
        os.utime(p, (t, t))  # new_named's filename date wins over its old mtime
    assert expired_audio(root, 30, now) == sorted([old_named, old_mtime])
    assert expired_audio(root, 0, now) == []
