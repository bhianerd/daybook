from datetime import datetime, timedelta, timezone

from daybook.align import assign_speakers, build_segments
from daybook.diarize import Turn
from daybook.timeline import Piece, Session
from daybook.transcribe import Word

T0 = datetime(2026, 12, 30, 17, 0, tzinfo=timezone.utc)


def test_assign_by_largest_overlap_and_nearest_fallback():
    turns = [Turn(0.0, 2.0, "A"), Turn(2.0, 5.0, "B"), Turn(8.0, 9.0, "A")]
    words = [
        Word(0.5, 0.9, " hi"),
        Word(1.8, 2.6, " there"),  # 0.2 s in A, 0.6 s in B -> B
        Word(5.3, 5.6, " gap"),  # no overlap, 0.3 s from B -> B
        Word(6.5, 6.8, " far"),  # > 1 s from any turn -> None
        Word(8.2, 8.4, " end"),
    ]
    assert assign_speakers(words, turns) == ["A", "B", "B", None, "A"]


def test_assign_handles_overlapping_turns():
    turns = [Turn(0.0, 10.0, "A"), Turn(3.0, 4.0, "B")]
    assert assign_speakers([Word(2.5, 3.5, " x"), Word(8.0, 8.5, " y")], turns) == ["A", "A"]
    assert assign_speakers([Word(3.1, 3.9, " x")], [Turn(3.0, 4.0, "B"), Turn(0.0, 3.2, "A")]) == ["B"]


def test_segments_break_on_speaker_file_and_silence():
    s = Session(0, [
        Piece(0.0, "f000", 10.0, 3.0, T0 + timedelta(seconds=10)),
        Piece(3.0, "f000", 40.0, 2.0, T0 + timedelta(seconds=40)),  # 27 s of silence removed before
        Piece(5.0, "f001", 0.0, 3.0, T0 + timedelta(seconds=60)),
    ])
    words = [Word(0.1, 0.4, " Hello"), Word(0.5, 0.9, " there."), Word(1.0, 1.5, " Hi."),
             Word(3.2, 3.6, " Later"), Word(5.1, 5.5, " next"), Word(5.6, 5.9, " file")]
    spk = ["S1", "S1", "S2", "S2", "S2", "S2"]
    segs = build_segments(s, words, spk)
    assert [(g.speaker, g.file_id, g.text) for g in segs] == [
        ("S1", "f000", "Hello there."), ("S2", "f000", "Hi."), ("S2", "f000", "Later"), ("S2", "f001", "next file")]
    later = segs[2]
    assert later.start == 40.2 and later.words[0].start == 40.2
    assert later.wall_start == T0 + timedelta(seconds=40.2)
    assert segs[3].wall_start == T0 + timedelta(seconds=60.1)
