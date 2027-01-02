"""`daybook doctor`: check that this machine can run the pipeline."""

from __future__ import annotations

import shutil
import subprocess
import sys

import numpy as np

from .config import Config


def _line(ok: bool | None, label: str, detail: str = "") -> bool:
    mark = {True: "OK  ", False: "FAIL", None: "WARN"}[ok]
    print(f"[{mark}] {label}{': ' + detail if detail else ''}")
    return ok is not False


def run(cfg: Config, full: bool = False) -> int:
    good = True
    good &= _line(sys.version_info[:2] in ((3, 10), (3, 11), (3, 12)), "Python", sys.version.split()[0])
    for tool in ("ffmpeg", "ffprobe"):
        good &= _line(shutil.which(tool) is not None, tool, shutil.which(tool) or "not on PATH")

    home = cfg.home
    in_git = False
    probe = home if home.exists() else home.parent
    try:
        in_git = subprocess.run(["git", "-C", str(probe), "rev-parse", "--is-inside-work-tree"],
                                capture_output=True, text=True).stdout.strip() == "true"
    except FileNotFoundError:
        pass
    good &= _line(not in_git, "Data root outside any git repo", str(home))

    from .transcribe import cuda_available, resolve_asr

    try:
        import torch

        if torch.cuda.is_available():
            props = torch.cuda.get_device_properties(0)
            _line(True, "PyTorch CUDA", f"{torch.__version__}, {props.name}, {props.total_memory / 2**30:.1f} GB")
        else:
            _line(None, "PyTorch CUDA", f"{torch.__version__} sees no GPU (diarization will run on CPU)")
    except ImportError:
        _line(None, "PyTorch", "not installed (needed for diarization)")
    _line(True if cuda_available() else None, "CTranslate2 CUDA (faster-whisper)",
          "GPU visible" if cuda_available() else "no GPU: whisper runs on CPU")
    model, device, compute = resolve_asr(cfg.asr_model, cfg.device, cfg.compute_type)
    _line(True, "ASR plan", f"{model} on {device} ({compute})")
    token = cfg.hf_token()
    _line(True if token else None, "Hugging Face token",
          "found" if token else "missing: the 'cluster' (ECAPA) backend will be used instead of pyannote")

    if full:
        try:
            from .transcribe import FasterWhisperTranscriber

            t = FasterWhisperTranscriber("tiny", cfg.device, "auto")
            t.transcribe(np.zeros(32000, np.float32))  # exercises cuBLAS/cuDNN on GPU
            t.close()
            good &= _line(True, "faster-whisper run", t.name + f" on {t.device}")
        except Exception as exc:
            good &= _line(False, "faster-whisper run", f"{type(exc).__name__}: {exc}"[:300])
        if token:
            try:
                from .diarize import PyannoteDiarizer

                PyannoteDiarizer(cfg.pyannote_model, token, cfg.device).close()
                good &= _line(True, "pyannote model", cfg.pyannote_model)
            except Exception as exc:
                good &= _line(False, "pyannote model", f"{type(exc).__name__}: {exc}"[:300])
    return 0 if good else 1
