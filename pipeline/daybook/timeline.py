"""Map times in silence-removed audio back to real files and wall-clock time.

After VAD, speech from many files is glued into "sessions" (one array per block of
speech). Each session keeps a list of pieces; a piece is a stretch of speech that is
contiguous in one source file. Any session time can be mapped back to
(file, offset in file) and to wall-clock time.
"""

from __future__ import annotations

import bisect
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime, timedelta

import numpy as np

from .ingest import SAMPLE_RATE, AudioFile


@dataclass(frozen=True)
class Piece:
    session_start: float  # seconds into the session audio
    file_id: str
    file_start: float  # seconds into the source file
    duration: float
    wall_start: datetime

    @property
    def session_end(self) -> float:
        return self.session_start + self.duration


@dataclass(frozen=True)
class SourceTime:
    file_id: str
    offset: float  # seconds into the source file
    wall: datetime
    piece_index: int


@dataclass
class Session:
    index: int
    pieces: list[Piece] = field(default_factory=list)
    audio: np.ndarray | None = None  # mono float32, 16 kHz; may be dropped to save memory

    @property
    def duration(self) -> float:
        return self.pieces[-1].session_end if self.pieces else 0.0

    def locate(self, t: float) -> SourceTime:
        """Map a session time to its source file offset and wall-clock time."""
        if not self.pieces:
            raise ValueError("empty session")
        starts = [p.session_start for p in self.pieces]
        i = max(0, bisect.bisect_right(starts, t) - 1)
        piece = self.pieces[i]
        local = min(max(t - piece.session_start, 0.0), piece.duration)
        return SourceTime(piece.file_id, piece.file_start + local,
                          piece.wall_start + timedelta(seconds=local), i)


def build_sessions(
    files: list[AudioFile],
    speech: dict[str, list[tuple[float, float]]],
    max_session_seconds: float,
    slice_audio: Callable[[str, float, float], np.ndarray] | None = None,
) -> list[Session]:
    """Pack each file's speech spans (file seconds) into sessions in wall-clock order.

    If ``slice_audio(file_id, start, end)`` is given, session audio is assembled too.
    """
    spans: list[tuple[datetime, AudioFile, float, float]] = []
    for f in files:
        for s, e in speech.get(f.file_id, []):
            if e > s:
                spans.append((f.start + timedelta(seconds=s), f, s, e))
    spans.sort(key=lambda x: x[0])

    sessions: list[Session] = []
    current = Session(0)
    chunks: list[np.ndarray] = []

    def flush() -> None:
        nonlocal current, chunks
        if current.pieces:
            if slice_audio is not None:
                current.audio = np.concatenate(chunks).astype(np.float32)
            sessions.append(current)
        current = Session(len(sessions))
        chunks = []

    for wall, f, s, e in spans:
        dur = e - s
        if current.pieces and current.duration + dur > max_session_seconds:
            flush()
        if slice_audio is not None:
            a = slice_audio(f.file_id, s, e)
            dur = len(a) / SAMPLE_RATE
            chunks.append(a)
        current.pieces.append(Piece(current.duration, f.file_id, s, dur, wall))
    flush()
    return sessions
