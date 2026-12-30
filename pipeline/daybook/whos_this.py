"""The nightly "Who's this?" list of unknown voices.

Each item keeps one embedding (in the data root, never the repo), where the voice
was heard (day + day-level speaker id), and a few sample *time ranges* in the
original audio files so a UI can play them. Items the user ignores expire after
``whos_this_days`` days (counted from when the item was first added).
"""

from __future__ import annotations

import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

import numpy as np

from .embedders import Calibration
from .store import l2_normalize, read_json, save_array, write_json


class WhosThis:
    def __init__(self, root: Path):
        self.root = Path(root)
        self._path = self.root / "queue.json"

    def _load(self) -> dict:
        return read_json(self._path, {"schema": 1, "items": {}})

    def _save(self, data: dict) -> None:
        write_json(self._path, data)

    def items(self) -> dict[str, dict]:
        return self._load()["items"]

    def get(self, item_id: str) -> dict | None:
        return self.items().get(item_id)

    def embedding(self, item_id: str) -> np.ndarray:
        return np.load(self.root / f"{item_id}.npy")

    def find_similar(self, embedding: np.ndarray, space: str, cal: Calibration) -> tuple[str | None, float]:
        """Pending item that is the same voice (similarity >= the space's merge threshold)."""
        best, best_sim = None, -1.0
        e = l2_normalize(embedding)
        for item_id, item in self.items().items():
            if item["space"] != space:
                continue
            sim = float(self.embedding(item_id) @ e)
            if sim > best_sim:
                best, best_sim = item_id, sim
        if best is not None and best_sim >= cal.merge_similarity:
            return best, best_sim
        return None, best_sim

    def add_or_merge(
        self, *, day: str, speaker: str, space: str, embedding: np.ndarray, cal: Calibration,
        seconds: float, samples: list[dict], suggestion: dict | None, now: datetime | None = None,
    ) -> str:
        now = now or datetime.now(timezone.utc)
        stamp = now.isoformat(timespec="seconds")
        item_id, _ = self.find_similar(embedding, space, cal)
        data = self._load()
        if item_id is None:
            item_id = uuid.uuid4().hex[:8]
            data["items"][item_id] = {
                "id": item_id, "space": space, "added_at": stamp, "last_seen": stamp,
                "speech_seconds": 0.0, "occurrences": [], "samples": [], "suggestion": None,
            }
            new_emb = l2_normalize(embedding)
        else:
            item = data["items"][item_id]
            w_old, w_new = max(item["speech_seconds"], 1.0), max(seconds, 1.0)
            new_emb = l2_normalize(self.embedding(item_id) * w_old + l2_normalize(embedding) * w_new)
        item = data["items"][item_id]
        occ = {"day": day, "speaker": speaker}
        if occ not in item["occurrences"]:
            item["occurrences"].append(occ)
            item["speech_seconds"] = round(item["speech_seconds"] + seconds, 1)
        item["last_seen"] = stamp
        item["samples"] = (item["samples"] + samples)[-5:]
        if suggestion:
            item["suggestion"] = suggestion
        save_array(self.root / f"{item_id}.npy", new_emb)
        self._save(data)
        return item_id

    def forget_day(self, day: str) -> list[str]:
        """Drop every reference to ``day`` (before that day is processed again, since its
        speaker ids may change). Items left with no occurrences are deleted. Returns them."""
        data = self._load()
        emptied = []
        for item_id, item in data["items"].items():
            if any(o["day"] == day for o in item["occurrences"]):
                item["occurrences"] = [o for o in item["occurrences"] if o["day"] != day]
                item["samples"] = [s for s in item["samples"] if s.get("day") != day]
                if not item["occurrences"]:
                    emptied.append(item_id)
        self._save(data)
        for item_id in emptied:
            self.remove(item_id)
        return emptied

    def clear_suggestions(self, person: str) -> None:
        data = self._load()
        changed = False
        for item in data["items"].values():
            if (item.get("suggestion") or {}).get("person", "").casefold() == person.casefold():
                item["suggestion"] = None
                changed = True
        if changed:
            self._save(data)

    def remove(self, item_id: str) -> dict | None:
        data = self._load()
        item = data["items"].pop(item_id, None)
        if item is not None:
            self._save(data)
            (self.root / f"{item_id}.npy").unlink(missing_ok=True)
        return item

    def expire(self, days: int, now: datetime | None = None) -> list[str]:
        now = now or datetime.now(timezone.utc)
        cutoff = now - timedelta(days=days)
        gone = [i for i, it in self.items().items() if datetime.fromisoformat(it["added_at"]) <= cutoff]
        for item_id in gone:
            self.remove(item_id)
        return gone
