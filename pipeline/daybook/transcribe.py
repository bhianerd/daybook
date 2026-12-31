"""Speech recognition with faster-whisper (word timestamps on)."""

from __future__ import annotations

import gc
import os
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

import numpy as np


@dataclass
class Word:
    start: float  # seconds in session audio
    end: float
    text: str  # includes leading space as whisper emits it
    prob: float = 1.0


class Transcriber(Protocol):
    name: str

    def transcribe(self, audio: np.ndarray) -> tuple[list[Word], str | None]: ...

    def close(self) -> None: ...


_DLLS_ADDED = False


def add_windows_cuda_dlls() -> None:
    """On Windows, let CTranslate2 find cuBLAS/cuDNN shipped in pip wheels.

    faster-whisper's CUDA backend needs cuBLAS 12 and cuDNN 9 DLLs on the search path.
    The PyTorch CUDA wheel bundles them in torch/lib, and the nvidia-*-cu12 wheels put
    them in site-packages/nvidia/*/bin; both are added here so no manual PATH edits are needed.
    """
    global _DLLS_ADDED
    if _DLLS_ADDED or sys.platform != "win32":
        return
    _DLLS_ADDED = True
    for base in map(Path, sys.path):
        candidates = [base / "torch" / "lib", *sorted((base / "nvidia").glob("*/bin"))]
        for d in candidates:
            if d.is_dir():
                os.add_dll_directory(str(d))
                os.environ["PATH"] = str(d) + os.pathsep + os.environ.get("PATH", "")


def cuda_available() -> bool:
    add_windows_cuda_dlls()
    try:
        import ctranslate2

        return ctranslate2.get_cuda_device_count() > 0
    except Exception:
        return False


def resolve_asr(model: str, device: str, compute_type: str) -> tuple[str, str, str]:
    """Pick defaults that fit an 8 GB GPU (or a CPU-only laptop)."""
    if device == "auto":
        device = "cuda" if cuda_available() else "cpu"
    if model == "auto":
        model = "large-v3-turbo" if device == "cuda" else "small"
    if compute_type == "auto":
        compute_type = "int8_float16" if device == "cuda" else "int8"
    return model, device, compute_type


class FasterWhisperTranscriber:
    def __init__(self, model: str = "auto", device: str = "auto", compute_type: str = "auto",
                 language: str | None = None, beam_size: int = 5):
        add_windows_cuda_dlls()
        from faster_whisper import WhisperModel

        self.model_name, self.device, self.compute_type = resolve_asr(model, device, compute_type)
        self.name = f"faster-whisper:{self.model_name}:{self.compute_type}"
        self.language = language
        self.beam_size = beam_size
        self._model = WhisperModel(self.model_name, device=self.device, compute_type=self.compute_type)

    def transcribe(self, audio: np.ndarray) -> tuple[list[Word], str | None]:
        segments, info = self._model.transcribe(
            audio,
            language=self.language,
            beam_size=self.beam_size,
            word_timestamps=True,
            vad_filter=False,  # silence is already removed; times must stay 1:1 with the session
            condition_on_previous_text=False,  # pieces from different moments are glued together
            # Detect the language per 30 s window, not once per session: Abs switches
            # between English and Telugu with his parents.
            multilingual=self.language is None,
        )
        words: list[Word] = []
        for seg in segments:
            for w in seg.words or []:
                if w.word.strip():
                    words.append(Word(float(w.start), float(w.end), w.word, float(w.probability)))
        return words, getattr(info, "language", None)

    def close(self) -> None:
        self._model = None
        free_gpu_memory()


def free_gpu_memory() -> None:
    gc.collect()
    try:
        import torch

        if torch.cuda.is_available():
            torch.cuda.empty_cache()
    except Exception:
        pass
