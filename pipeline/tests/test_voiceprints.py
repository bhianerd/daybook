import numpy as np
import pytest

from daybook.embedders import Calibration
from daybook.store import l2_normalize
from daybook.voiceprints import VoiceprintStore

CAL = Calibration(midpoint=0.5, scale=12.0, merge_similarity=0.7)
rng = np.random.default_rng(0)


def voice(base, noise=0.3):
    return l2_normalize(base + noise * rng.standard_normal(base.shape))


@pytest.fixture
def bases():
    return [l2_normalize(rng.standard_normal(64)) for _ in range(3)]


def test_match_known_and_refuse_unknown(tmp_path, bases):
    vp = VoiceprintStore(tmp_path)
    vp.add_clip("Alex", "s", voice(bases[0], 0.05))
    vp.add_clip("Sam", "s", voice(bases[1], 0.05))
    m = vp.match(voice(bases[0], 0.05), "s", CAL, min_confidence=0.8, margin=0.05)
    assert m.name == "Alex" and m.confidence > 0.9
    stranger = vp.match(bases[2], "s", CAL, min_confidence=0.8, margin=0.05)
    assert stranger.person_id is None and stranger.name is None  # never guess
    assert vp.match(bases[0], "other-space", CAL, 0.8, 0.05).best_name is None  # spaces never mix


def test_ambiguous_match_stays_unknown(tmp_path, bases):
    vp = VoiceprintStore(tmp_path)
    vp.add_clip("Twin1", "s", bases[0])
    vp.add_clip("Twin2", "s", l2_normalize(bases[0] + 0.01 * bases[1]))
    m = vp.match(bases[0], "s", CAL, min_confidence=0.5, margin=0.05)
    assert m.person_id is None and m.best_name in ("Twin1", "Twin2")


def test_confirmed_clips_improve_match_and_are_capped(tmp_path, bases):
    vp = VoiceprintStore(tmp_path, max_clips=4)
    probe = voice(bases[0], 0.15)
    vp.add_clip("Alex", "s", voice(bases[0], 0.15))
    before = vp.match(probe, "s", CAL, 0.8, 0.05).similarity
    for _ in range(6):
        vp.add_clip("alex", "s", voice(bases[0], 0.15))  # names are case-insensitive
    after = vp.match(probe, "s", CAL, 0.8, 0.05).similarity
    assert after > before
    assert len(vp.people()) == 1
    assert vp.clips(vp.find_person("Alex"), "s").shape[0] == 4


def test_forget_deletes_embeddings(tmp_path, bases):
    vp = VoiceprintStore(tmp_path)
    pid = vp.add_clip("Alex", "s", bases[0])
    assert (tmp_path / f"{pid}.npz").exists()
    assert vp.forget("ALEX") == pid
    assert not (tmp_path / f"{pid}.npz").exists() and vp.people() == {}
    assert vp.match(bases[0], "s", CAL, 0.8, 0.05).best_name is None


def test_blocked_voices(tmp_path, bases):
    vp = VoiceprintStore(tmp_path)
    bid = vp.add_block("tv", "s", bases[0])
    kind, sim = vp.blocked_match(voice(bases[0], 0.05), "s", CAL)
    assert kind == "tv" and sim > 0.9
    assert vp.blocked_match(bases[0], "x", CAL) == (None, -1.0)
    assert vp.remove_block(bid) and vp.blocked_match(bases[0], "s", CAL)[0] is None


def test_confidence_is_monotonic():
    sims = np.linspace(-1, 1, 21)
    confs = [CAL.confidence(s) for s in sims]
    assert all(a <= b for a, b in zip(confs, confs[1:]))
    assert CAL.confidence(CAL.midpoint) == pytest.approx(0.5)
