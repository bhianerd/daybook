import os
from datetime import datetime, timedelta, timezone

import numpy as np
import pytest

from conftest import needs_ffmpeg, write_wav
from daybook.ingest import SAMPLE_RATE, discover, parse_watch_timestamp
from daybook.timeline import build_sessions
from daybook.ingest import AudioFile

T0 = datetime(2026, 12, 30, 17, 0, 0, tzinfo=timezone.utc)


def test_parse_watch_timestamp():
    assert parse_watch_timestamp("daybook-20261230T170512Z-0007.m4a") == T0 + timedelta(minutes=5, seconds=12)
    assert parse_watch_timestamp("Recording 12.m4a") is None
    assert parse_watch_timestamp("daybook-20261230T170512-0007.m4a") is None  # no Z: not UTC, ignore


@needs_ffmpeg
def test_discover_timestamp_sources(tmp_path):
    tone = np.zeros(SAMPLE_RATE * 2, np.float32)
    write_wav(tmp_path / "daybook-20261230T170000Z-0001.wav", tone)
    other = write_wav(tmp_path / "voice memo.wav", tone)
    mtime = (T0 + timedelta(hours=1)).timestamp()
    os.utime(other, (mtime, mtime))
    (tmp_path / "notes.txt").write_text("not audio")

    files = discover(tmp_path)
    assert [f.timestamp_source for f in files] == ["filename", "mtime"]
    assert files[0].start == T0
    # mtime is treated as the END of the recording.
    assert abs((files[1].start - (T0 + timedelta(hours=1, seconds=-2))).total_seconds()) < 0.05

    start = datetime(2026, 12, 30, 9, 0, tzinfo=timezone(timedelta(hours=-6)))
    files = discover(tmp_path, start_override=start)
    assert [f.timestamp_source for f in files] == ["override", "override"]
    assert files[1].start == files[0].end  # laid end to end


def _file(fid, start, dur):
    return AudioFile(fid, None, start, dur, "filename")


def test_sessions_map_back_to_files_and_wall_clock():
    a = _file("f000", T0, 60)
    b = _file("f001", T0 + timedelta(minutes=10), 60)
    speech = {"f000": [(5.0, 10.0), (30.0, 32.0)], "f001": [(1.0, 4.0)]}
    sessions = build_sessions([a, b], speech, max_session_seconds=1e9)
    assert len(sessions) == 1
    s = sessions[0]
    assert s.duration == pytest.approx(10.0)
    loc = s.locate(6.0)  # 1 s into the second piece
    assert (loc.file_id, loc.offset) == ("f000", pytest.approx(31.0))
    assert loc.wall == T0 + timedelta(seconds=31)
    loc = s.locate(8.5)  # 1.5 s into file b's piece
    assert (loc.file_id, loc.offset) == ("f001", pytest.approx(2.5))
    assert loc.wall == T0 + timedelta(minutes=10, seconds=2.5)


def test_sessions_split_and_carry_audio():
    a = _file("f000", T0, 100)
    speech = {"f000": [(0.0, 4.0), (10.0, 14.0), (20.0, 24.0)]}
    audio = np.arange(100 * SAMPLE_RATE, dtype=np.float32)
    sessions = build_sessions([a], speech, max_session_seconds=8.0,
                              slice_audio=lambda fid, s, e: audio[int(s * SAMPLE_RATE):int(e * SAMPLE_RATE)])
    assert [len(s.pieces) for s in sessions] == [2, 1]
    assert len(sessions[0].audio) == 8 * SAMPLE_RATE
    # Sample 4 s into session 0 is file second 10.
    assert sessions[0].audio[4 * SAMPLE_RATE] == audio[10 * SAMPLE_RATE]
    assert sessions[1].locate(0.0).offset == 20.0
