"""Layout of the data root and small helpers for safe file writes.

    <home>/
      audio/                    raw audio (pruned after `raw_audio_days`)
      days/YYYY-MM-DD/          transcript.json, transcript.md
      voiceprints/people.json   person records; embeddings in <person_id>.npz
      voiceprints/blocked.json  "TV" and "never keep" voices; embeddings in blocked.npz
      whos_this/queue.json      unknown voices; embeddings in whos_this/<item_id>.npy
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path
from typing import Any

import numpy as np


class Store:
    def __init__(self, home: Path):
        self.home = Path(home)

    @property
    def days_dir(self) -> Path:
        return self.home / "days"

    @property
    def voiceprints_dir(self) -> Path:
        return self.home / "voiceprints"

    @property
    def whos_this_dir(self) -> Path:
        return self.home / "whos_this"

    def day_dir(self, day: str) -> Path:
        return self.days_dir / day

    def transcript_path(self, day: str) -> Path:
        return self.day_dir(day) / "transcript.json"

    def all_transcripts(self) -> list[Path]:
        return sorted(self.days_dir.glob("*/transcript.json"))


def write_json(path: Path, data: Any) -> None:
    """Write JSON atomically so a crash never leaves a half-written file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, ensure_ascii=False)
            fh.write("\n")
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def read_json(path: Path, default: Any = None) -> Any:
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def save_array(path: Path, arr: np.ndarray) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp.npy")
    np.save(tmp, np.asarray(arr, dtype=np.float32))
    os.replace(tmp, path)


def l2_normalize(x: np.ndarray) -> np.ndarray:
    x = np.asarray(x, dtype=np.float32)
    norm = np.linalg.norm(x, axis=-1, keepdims=True)
    return x / np.maximum(norm, 1e-12)
