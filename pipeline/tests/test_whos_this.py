from datetime import datetime, timedelta, timezone

import numpy as np

from daybook import transcript as tx
from daybook.actions import Daybook
from daybook.embedders import CALIBRATIONS
from daybook.process import DaySpeaker, identify
from daybook.store import l2_normalize

SPACE = "mfcc-stats"
CAL = CALIBRATIONS[SPACE]
rng = np.random.default_rng(1)
NOW = datetime(2026, 12, 30, 23, 0, tzinfo=timezone.utc)


def vec(seed):
    return l2_normalize(np.random.default_rng(seed).standard_normal(40))


def near(v, eps=0.02):
    return l2_normalize(v + eps * rng.standard_normal(v.shape))


def fake_transcript(db, day, speakers):
    data = {
        "schema": tx.SCHEMA, "day": day, "timezone": "UTC", "generated_at": "x", "source_dir": "x",
        "models": {"asr": "fake", "diarizer": "fake", "embedding_space": SPACE},
        "files": [{"id": "f000", "name": "a.m4a"}],
        "speakers": {s: {"status": "unknown", "person": None, "confidence": None, "speech_seconds": 5,
                         "whos_this": None} for s in speakers},
        "segments": [{"id": f"f000@{i}", "start": f"{day}T10:00:0{i}+00:00", "end": f"{day}T10:00:0{i}+00:00",
                      "speaker": s, "person": None, "confidence": None, "text": f"line {i}",
                      "source": {"file": "f000", "start": i, "end": i + 1.0}, "words": []}
                     for i, s in enumerate(speakers)],
        "dropped": {"tv_seconds": 0.0, "never_keep_seconds": 0.0},
    }
    tx.save(db.store.transcript_path(day), data)


def queue(db, day, speaker, emb, now=NOW):
    return db.queue.add_or_merge(day=day, speaker=speaker, space=SPACE, embedding=emb, cal=CAL, seconds=5,
                                 samples=[], suggestion=None, now=now)


def test_same_voice_merges_into_one_item(cfg):
    db = Daybook(cfg)
    a = vec(1)
    i1 = queue(db, "2026-12-29", "S1", a)
    i2 = queue(db, "2026-12-30", "S3", near(a))
    i3 = queue(db, "2026-12-30", "S2", vec(2))
    assert i1 == i2 != i3
    assert len(db.queue.get(i1)["occurrences"]) == 2


def test_expiry_after_seven_days(cfg):
    db = Daybook(cfg)
    old = queue(db, "2026-12-20", "S1", vec(1), now=NOW - timedelta(days=7, minutes=1))
    fresh = queue(db, "2026-12-29", "S1", vec(2), now=NOW - timedelta(days=6))
    assert db.prune(now=NOW, dry_run=True)["whos_this_expired"] == [old]
    assert db.queue.get(old) is not None  # dry run deletes nothing
    assert db.prune(now=NOW)["whos_this_expired"] == [old]
    assert db.queue.get(old) is None and db.queue.get(fresh) is not None
    assert not (db.store.whos_this_dir / f"{old}.npy").exists()


def test_naming_updates_transcripts_and_resolves_matches(cfg):
    db = Daybook(cfg)
    a = vec(1)
    fake_transcript(db, "2026-12-29", ["S1", "S2"])
    fake_transcript(db, "2026-12-30", ["S1"])
    first = queue(db, "2026-12-29", "S1", a)
    # A second pending item for the same voice that did not merge (e.g. a noisier day).
    second = "manual"
    data = db.queue._load()
    data["items"][second] = {"id": second, "space": SPACE, "added_at": NOW.isoformat(), "last_seen": NOW.isoformat(),
                             "speech_seconds": 5, "occurrences": [{"day": "2026-12-30", "speaker": "S1"}],
                             "samples": [], "suggestion": None}
    db.queue._save(data)
    np.save(db.store.whos_this_dir / f"{second}.npy", near(a, 0.05))

    resolved = db.name(first, "Alex")
    assert set(resolved) == {first, second}
    assert db.queue.items() == {}
    d1 = tx.load(db.store.transcript_path("2026-12-29"))
    assert d1["speakers"]["S1"]["person"] == "Alex" and d1["segments"][0]["person"] == "Alex"
    assert d1["segments"][1]["person"] is None  # S2 untouched
    d2 = tx.load(db.store.transcript_path("2026-12-30"))
    assert d2["segments"][0]["person"] == "Alex"
    assert "Alex" in db.store.transcript_path("2026-12-29").with_suffix(".md").read_text()

    # The next day the voice is recognised automatically.
    sp = DaySpeaker("S4", near(a), 10.0)
    identify([sp], SPACE, CAL, cfg, db.people)
    assert sp.status == "known" and sp.person == "Alex" and sp.confidence >= cfg.match_confidence


def test_mark_tv_drops_text_and_future_matches(cfg):
    db = Daybook(cfg)
    tv = vec(3)
    fake_transcript(db, "2026-12-30", ["S1", "S2", "S1"])
    item = queue(db, "2026-12-30", "S1", tv)
    dropped = db.block(item, "tv")
    assert dropped == 2.0
    data = tx.load(db.store.transcript_path("2026-12-30"))
    assert [s["speaker"] for s in data["segments"]] == ["S2"]
    assert "S1" not in data["speakers"] and data["dropped"]["tv_seconds"] == 2.0
    sp = DaySpeaker("S1", near(tv), 30.0)
    identify([sp], SPACE, CAL, cfg, db.people)
    assert sp.status == "tv"


def test_never_keep_with_and_without_remembering(cfg):
    db = Daybook(cfg)
    v = vec(4)
    fake_transcript(db, "2026-12-30", ["S1", "S2"])
    item = queue(db, "2026-12-30", "S2", v)
    db.block(item, "never_keep", remember_voice=False)
    assert db.people.blocked() == {} and db.queue.items() == {}
    assert not (db.store.whos_this_dir / f"{item}.npy").exists()
    assert [s["speaker"] for s in tx.load(db.store.transcript_path("2026-12-30"))["segments"]] == ["S1"]

    item = queue(db, "2026-12-30", "S1", v)
    db.block(item, "never_keep")
    sp = DaySpeaker("S9", near(v), 30.0)
    identify([sp], SPACE, CAL, cfg, db.people)
    assert sp.status == "never_keep"


def test_forget_person_everywhere(cfg):
    db = Daybook(cfg)
    fake_transcript(db, "2026-12-30", ["S1", "S2"])
    item = queue(db, "2026-12-30", "S1", vec(5))
    db.name(item, "Alex")
    assert db.forget_person("alex", drop_text=False)
    data = tx.load(db.store.transcript_path("2026-12-30"))
    assert data["segments"][0]["person"] is None and data["speakers"]["S1"]["status"] == "unknown"
    assert db.people.people() == {} and list(db.store.voiceprints_dir.glob("*.npz")) == []
    assert not db.forget_person("Alex")


def test_reprocessing_a_day_drops_stale_references(cfg):
    db = Daybook(cfg)
    only_today = queue(db, "2026-12-30", "S1", vec(1))
    both = queue(db, "2026-12-29", "S2", vec(2))
    queue(db, "2026-12-30", "S4", near(vec(2)))
    assert db.queue.forget_day("2026-12-30") == [only_today]
    assert db.queue.get(only_today) is None
    assert db.queue.get(both)["occurrences"] == [{"day": "2026-12-29", "speaker": "S2"}]
