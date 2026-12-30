"""Per-person voiceprints and blocked ("TV" / "never keep") voices.

A person holds a capped set of *confirmed* clip embeddings per embedding space; their
centroid is the voiceprint. Only clips the user confirmed (by naming a "Who's this?"
item) are added, so automatic matches can never drift a voiceprint.
"""

from __future__ import annotations

import os
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

from .embedders import Calibration
from .store import l2_normalize, read_json, save_array, write_json


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


@dataclass
class Match:
    person_id: str | None  # None = not confident enough: treat as unknown
    name: str | None
    confidence: float
    similarity: float
    best_name: str | None  # best candidate even when not accepted (for suggestions)


def similarity_to_clips(embedding: np.ndarray, clips: np.ndarray) -> float:
    """Best of: cosine to the centroid, and mean cosine to the 3 closest confirmed clips."""
    if len(clips) == 0:
        return -1.0
    e = l2_normalize(embedding)
    centroid = l2_normalize(clips.mean(0))
    sims = np.sort(clips @ e)[::-1]
    return float(max(centroid @ e, sims[:3].mean()))


class VoiceprintStore:
    def __init__(self, root: Path, max_clips: int = 50):
        self.root = Path(root)
        self.max_clips = max_clips
        self._index_path = self.root / "people.json"
        self._blocked_path = self.root / "blocked.json"

    # ---- people -------------------------------------------------------------
    def _index(self) -> dict:
        return read_json(self._index_path, {"schema": 1, "people": {}})

    def people(self) -> dict[str, dict]:
        return self._index()["people"]

    def find_person(self, name: str) -> str | None:
        key = name.strip().casefold()
        for pid, rec in self.people().items():
            if rec["name"].casefold() == key:
                return pid
        return None

    def _clips_path(self, person_id: str) -> Path:
        return self.root / f"{person_id}.npz"

    def clips(self, person_id: str, space: str) -> np.ndarray:
        path = self._clips_path(person_id)
        if not path.exists():
            return np.zeros((0, 0), np.float32)
        with np.load(path) as data:
            return data[space] if space in data.files else np.zeros((0, 0), np.float32)

    def add_clip(self, name: str, space: str, embedding: np.ndarray) -> str:
        """Add a confirmed clip for ``name`` (creating the person if new)."""
        index = self._index()
        pid = self.find_person(name)
        if pid is None:
            pid = "p_" + uuid.uuid4().hex[:10]
            index["people"][pid] = {"name": name.strip(), "created_at": now_iso(), "clips": {}}
        path = self._clips_path(pid)
        arrays: dict[str, np.ndarray] = {}
        if path.exists():
            with np.load(path) as data:
                arrays = {k: data[k] for k in data.files}
        vec = l2_normalize(embedding)[None, :]
        prev = arrays.get(space)
        arrays[space] = vec if prev is None or prev.size == 0 else np.concatenate([prev, vec])[-self.max_clips:]
        self.root.mkdir(parents=True, exist_ok=True)
        tmp = path.with_name(f".{path.stem}.tmp.npz")
        np.savez(tmp, **arrays)
        os.replace(tmp, path)
        rec = index["people"][pid]
        rec["clips"] = {k: int(len(v)) for k, v in arrays.items()}
        rec["updated_at"] = now_iso()
        write_json(self._index_path, index)
        return pid

    def touch_matched(self, person_id: str, day: str) -> None:
        index = self._index()
        if person_id in index["people"]:
            index["people"][person_id]["last_seen_day"] = day
            write_json(self._index_path, index)

    def forget(self, name: str) -> str | None:
        """Delete a person and every stored embedding of theirs. Returns their id."""
        pid = self.find_person(name)
        if pid is None:
            return None
        index = self._index()
        index["people"].pop(pid, None)
        write_json(self._index_path, index)
        self._clips_path(pid).unlink(missing_ok=True)
        return pid

    def match(self, embedding: np.ndarray, space: str, cal: Calibration,
              min_confidence: float, margin: float) -> Match:
        scored = []
        for pid, rec in self.people().items():
            clips = self.clips(pid, space)
            if clips.size:
                scored.append((similarity_to_clips(embedding, clips), pid, rec["name"]))
        if not scored:
            return Match(None, None, 0.0, -1.0, None)
        scored.sort(reverse=True)
        sim, pid, name = scored[0]
        conf = cal.confidence(sim)
        runner_up = scored[1][0] if len(scored) > 1 else -1.0
        accepted = conf >= min_confidence and sim - runner_up >= margin
        return Match(pid if accepted else None, name if accepted else None, round(conf, 3), round(sim, 4), name)

    # ---- blocked voices -----------------------------------------------------
    def _blocked(self) -> dict:
        return read_json(self._blocked_path, {"schema": 1, "voices": {}})

    def blocked(self) -> dict[str, dict]:
        return self._blocked()["voices"]

    def add_block(self, kind: str, space: str, embedding: np.ndarray) -> str:
        assert kind in ("tv", "never_keep")
        data = self._blocked()
        bid = "b_" + uuid.uuid4().hex[:10]
        save_array(self.root / "blocked" / f"{bid}.npy", l2_normalize(embedding))
        data["voices"][bid] = {"kind": kind, "space": space, "created_at": now_iso()}
        write_json(self._blocked_path, data)
        return bid

    def remove_block(self, block_id: str) -> bool:
        data = self._blocked()
        if data["voices"].pop(block_id, None) is None:
            return False
        (self.root / "blocked" / f"{block_id}.npy").unlink(missing_ok=True)
        write_json(self._blocked_path, data)
        return True

    def blocked_match(self, embedding: np.ndarray, space: str, cal: Calibration) -> tuple[str | None, float]:
        """Return (kind, similarity) of the closest blocked voice in this space, or (None, -1)."""
        best_kind, best_sim = None, -1.0
        e = l2_normalize(embedding)
        for bid, rec in self.blocked().items():
            if rec["space"] != space:
                continue
            path = self.root / "blocked" / f"{bid}.npy"
            if path.exists():
                sim = float(np.load(path) @ e)
                if sim > best_sim:
                    best_kind, best_sim = rec["kind"], sim
        return best_kind, best_sim
