"""Silence removal with Silero VAD (the ONNX model bundled inside faster-whisper).

Runs on CPU, needs no download, and returns speech spans in seconds of the input.
"""

from __future__ import annotations

import numpy as np

from .ingest import SAMPLE_RATE


def speech_spans(
    audio: np.ndarray,
    threshold: float = 0.5,
    min_silence_ms: int = 1000,
    speech_pad_ms: int = 200,
    min_speech_ms: int = 250,
) -> list[tuple[float, float]]:
    from faster_whisper.vad import VadOptions, get_speech_timestamps

    if len(audio) < SAMPLE_RATE // 10:
        return []
    opts = VadOptions(
        threshold=threshold,
        min_silence_duration_ms=min_silence_ms,
        speech_pad_ms=speech_pad_ms,
        min_speech_duration_ms=min_speech_ms,
    )
    stamps = get_speech_timestamps(audio, vad_options=opts, sampling_rate=SAMPLE_RATE)
    return merge_spans([(d["start"] / SAMPLE_RATE, d["end"] / SAMPLE_RATE) for d in stamps], gap=0.0)


def merge_spans(spans: list[tuple[float, float]], gap: float = 0.0) -> list[tuple[float, float]]:
    """Merge spans that overlap or are closer than ``gap`` seconds."""
    out: list[tuple[float, float]] = []
    for s, e in sorted(spans):
        if out and s - out[-1][1] <= gap:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out
