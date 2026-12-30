"""Give each word a speaker, then group words into transcript segments.

Word-to-speaker assignment follows WhisperX's approach (largest time overlap with a
diarization turn, nearest turn as a fallback), applied to pyannote's *exclusive*
diarization where available so overlapping speech can't double-assign a word.
"""

from __future__ import annotations

import bisect
from dataclasses import dataclass, field
from datetime import datetime, timedelta

from .diarize import Turn
from .timeline import Session
from .transcribe import Word

SENTENCE_END = (".", "?", "!", "…")


def assign_speakers(words: list[Word], turns: list[Turn], max_gap: float = 1.0) -> list[str | None]:
    """Label each word with the speaker of the turn it overlaps most.

    A word that overlaps no turn takes the nearest turn within ``max_gap`` seconds,
    otherwise None.
    """
    turns = sorted(turns, key=lambda t: t.start)
    starts = [t.start for t in turns]
    reach: list[float] = []  # reach[j] = latest end among turns[0..j]
    for t in turns:
        reach.append(max(t.end, reach[-1]) if reach else t.end)
    out: list[str | None] = []
    for w in words:
        best, best_overlap = None, 0.0
        # Only turns starting before the word ends can overlap it; scan back while one might.
        i = bisect.bisect_left(starts, w.end)
        j = i - 1
        while j >= 0 and reach[j] > w.start:
            t = turns[j]
            overlap = min(w.end, t.end) - max(w.start, t.start)
            if overlap > best_overlap:
                best, best_overlap = t.speaker, overlap
            j -= 1
        if best is None:
            mid = (w.start + w.end) / 2
            nearest, dist = None, max_gap
            for k in (i - 1, i):
                if 0 <= k < len(turns):
                    t = turns[k]
                    d = 0.0 if t.start <= mid <= t.end else min(abs(mid - t.start), abs(mid - t.end))
                    if d <= dist:
                        nearest, dist = t.speaker, d
            best = nearest
        out.append(best)
    return out


@dataclass
class SegWord:
    text: str
    start: float  # seconds into the source file
    end: float
    prob: float


@dataclass
class Segment:
    speaker: str | None  # day-level speaker id, e.g. "S1"
    file_id: str
    start: float  # seconds into the source file
    end: float
    wall_start: datetime
    wall_end: datetime
    words: list[SegWord] = field(default_factory=list)

    @property
    def text(self) -> str:
        return "".join(w.text for w in self.words).strip()


def build_segments(
    session: Session,
    words: list[Word],
    speakers: list[str | None],
    max_gap: float = 1.5,
    soft_max: float = 20.0,
    hard_max: float = 45.0,
) -> list[Segment]:
    """Group consecutive words into segments that never cross a speaker change,
    a file boundary, or a removed silence longer than ``max_gap`` seconds."""
    segments: list[Segment] = []
    cur: Segment | None = None
    for w, spk in zip(words, speakers):
        loc = session.locate(w.start)
        piece = session.pieces[loc.piece_index]
        end_local = min(max(w.end - piece.session_start, 0.0), piece.duration)
        start, end = loc.offset, max(piece.file_start + end_local, loc.offset)
        wall_end = piece.wall_start + timedelta(seconds=end_local)
        sw = SegWord(w.text, round(start, 3), round(end, 3), round(w.prob, 3))
        if cur is not None:
            long_enough = cur.end - cur.start >= soft_max and cur.words[-1].text.rstrip().endswith(SENTENCE_END)
            if (spk != cur.speaker or loc.file_id != cur.file_id or start - cur.end > max_gap
                    or long_enough or cur.end - cur.start >= hard_max):
                segments.append(cur)
                cur = None
        if cur is None:
            cur = Segment(spk, loc.file_id, start, end, loc.wall, wall_end)
        cur.words.append(sw)
        cur.end, cur.wall_end = max(cur.end, end), max(cur.wall_end, wall_end)
    if cur is not None:
        segments.append(cur)
    return segments
