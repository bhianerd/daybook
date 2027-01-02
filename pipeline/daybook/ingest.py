"""Find a day's audio files, work out when each one started, and decode them.

Any recorder works. Start times come from, in order of preference:
  1. a CLI override (`--start`): files are laid end to end from that time;
  2. the watch app's filename pattern ``daybook-YYYYMMDDTHHMMSSZ-NNNN.<ext>`` (UTC);
  3. the file's modification time minus its duration (most recorders write the
     file as they go, so mtime is roughly the end of the recording).
"""

from __future__ import annotations

import re
import shutil
import subprocess
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

import numpy as np

SAMPLE_RATE = 16000
AUDIO_EXTENSIONS = {
    ".m4a", ".aac", ".caf", ".wav", ".mp3", ".flac", ".ogg", ".opus", ".mp4", ".mov", ".amr", ".3gp", ".webm",
}
WATCH_NAME = re.compile(r"^daybook-(\d{8}T\d{6})Z-(\d+)\.[A-Za-z0-9]+$")
# How the iPhone names recordings on the NAS since build 16: a folder per local day and
# the local start time with its UTC offset, e.g. 2027-01-01/14-05-32_UTC-0600.m4a.
NAS_NAME = re.compile(r"^(\d{2})-(\d{2})-(\d{2})_UTC([+-])(\d{2})(\d{2})(?:_\d+)?\.m4a$")
DAY_FOLDER = re.compile(r"^\d{4}-\d{2}-\d{2}$")


@dataclass
class AudioFile:
    file_id: str  # short stable id inside one day, e.g. "f003"
    path: Path
    start: datetime  # timezone-aware wall-clock start
    duration: float  # seconds
    timestamp_source: str  # filename | mtime | override

    @property
    def end(self) -> datetime:
        return self.start + timedelta(seconds=self.duration)


def parse_nas_name(day: str, name: str) -> datetime | None:
    """The exact start of a recording from its NAS day folder and file name, or None."""
    m = NAS_NAME.match(name)
    if not m or not DAY_FOLDER.match(day):
        return None
    h, mi, s, sign, oh, om = m.groups()
    offset = timedelta(hours=int(oh), minutes=int(om)) * (-1 if sign == "-" else 1)
    y, mo, d = (int(x) for x in day.split("-"))
    return datetime(y, mo, d, int(h), int(mi), int(s), tzinfo=timezone(offset))


def parse_watch_timestamp(name: str) -> datetime | None:
    m = WATCH_NAME.match(name)
    if not m:
        return None
    return datetime.strptime(m.group(1), "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc)


def _require(tool: str) -> str:
    exe = shutil.which(tool)
    if not exe:
        raise RuntimeError(f"{tool} not found on PATH. Install ffmpeg (it includes {tool}).")
    return exe


def probe_duration(path: Path) -> float:
    out = subprocess.run(
        [_require("ffprobe"), "-v", "error", "-show_entries", "format=duration",
         "-of", "default=noprint_wrappers=1:nokey=1", str(path)],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    try:
        return float(out)
    except ValueError:
        # Some containers (e.g. a crash-truncated chunk) have no duration header: decode to measure.
        return len(decode(path)) / SAMPLE_RATE


def decode(path: Path) -> np.ndarray:
    """Decode any audio ffmpeg understands to mono float32 at 16 kHz."""
    proc = subprocess.run(
        [_require("ffmpeg"), "-nostdin", "-v", "error", "-i", str(path),
         "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "f32le", "-"],
        capture_output=True, check=False,
    )
    if proc.returncode != 0 and not proc.stdout:
        raise RuntimeError(f"ffmpeg could not decode {path.name}: {proc.stderr.decode(errors='replace')[-300:]}")
    # A truncated chunk may decode partially with an error; keep what we got.
    return np.frombuffer(proc.stdout, dtype=np.float32).copy()


def discover(folder: Path, start_override: datetime | None = None) -> list[AudioFile]:
    folder = Path(folder)
    paths = sorted(p for p in folder.iterdir() if p.is_file() and p.suffix.lower() in AUDIO_EXTENSIONS
                   and not p.name.startswith("."))
    files: list[AudioFile] = []
    cursor = start_override
    for i, path in enumerate(paths):
        try:
            duration = probe_duration(path)
        except (subprocess.CalledProcessError, RuntimeError):
            continue  # unreadable file: skip rather than fail the whole day
        if duration <= 0:
            continue
        if cursor is not None:
            start, source = cursor, "override"
            cursor = cursor + timedelta(seconds=duration)
        elif (ts := parse_watch_timestamp(path.name)) is not None:
            start, source = ts, "filename"
        else:
            mtime = datetime.fromtimestamp(path.stat().st_mtime, tz=timezone.utc)
            start, source = mtime - timedelta(seconds=duration), "mtime"
        files.append(AudioFile(f"f{i:03d}", path, start, duration, source))
    files.sort(key=lambda f: (f.start, f.path.name))
    return files
