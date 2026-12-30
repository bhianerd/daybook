"""Shared test helpers. All audio is synthesized at test time into temp dirs (never committed)."""

from __future__ import annotations

import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from daybook.config import Config  # noqa: E402
from daybook.ingest import SAMPLE_RATE, decode  # noqa: E402

# Two clearly different synthetic voices (espeak-ng).
VOICE_A = ["-v", "en-us", "-p", "35", "-s", "160"]
VOICE_B = ["-v", "en-us+f3", "-p", "85", "-s", "175"]


def have(tool: str) -> bool:
    return shutil.which(tool) is not None


needs_ffmpeg = pytest.mark.skipif(not have("ffmpeg"), reason="ffmpeg not installed")
needs_espeak = pytest.mark.skipif(not (have("espeak-ng") and have("ffmpeg")), reason="espeak-ng/ffmpeg missing")


def say(voice: list[str], text: str, tmp: Path) -> np.ndarray:
    wav = tmp / f"say-{abs(hash((tuple(voice), text)))}.wav"
    subprocess.run(["espeak-ng", *voice, "-w", str(wav), text], check=True)
    return decode(wav)


def silence(seconds: float) -> np.ndarray:
    return np.zeros(int(seconds * SAMPLE_RATE), np.float32)


def write_wav(path: Path, audio: np.ndarray) -> Path:
    import wave

    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2")
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(pcm.tobytes())
    return path


def write_watch_chunks(folder: Path, audio: np.ndarray, start: datetime, chunk_seconds: float = 20.0) -> list[Path]:
    """Split audio into AAC .m4a chunks named like the watch app does."""
    folder.mkdir(parents=True, exist_ok=True)
    n = int(chunk_seconds * SAMPLE_RATE)
    paths = []
    for i in range(0, len(audio), n):
        t = start + timedelta(seconds=i / SAMPLE_RATE)
        name = f"daybook-{t.astimezone(timezone.utc):%Y%m%dT%H%M%S}Z-{i // n + 1:04d}.m4a"
        tmp_wav = write_wav(folder / f".tmp-{i}.wav", audio[i:i + n])
        out = folder / name
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(tmp_wav), "-c:a", "aac",
                        "-b:a", "32k", str(out)], check=True)
        tmp_wav.unlink()
        paths.append(out)
    return paths


def conversation(tmp: Path, lines: list[tuple[str, str]], gap: float = 0.8) -> np.ndarray:
    parts = [silence(1.0)]
    for who, text in lines:
        if who == "pause":
            parts.append(silence(float(text)))
            continue
        parts.append(say(VOICE_A if who == "A" else VOICE_B, text, tmp))
        parts.append(silence(gap))
    return np.concatenate(parts)


@pytest.fixture
def cfg(tmp_path: Path) -> Config:
    return Config(home=tmp_path / "Daybook", timezone="America/Chicago", embedder="mfcc",
                  diarizer="cluster", min_speaker_seconds=2.0)
