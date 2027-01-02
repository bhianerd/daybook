"""Speaker-embedding models for the ungated diarization backend.

Each embedder declares its own "embedding space": voiceprints are only compared
within the same space, and each space carries its own similarity calibration.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol

import numpy as np

from .ingest import SAMPLE_RATE
from .store import l2_normalize


@dataclass(frozen=True)
class Calibration:
    """Maps cosine similarity to a 0..1 confidence: 1 / (1 + exp(-scale * (sim - midpoint)))."""

    midpoint: float
    scale: float
    merge_similarity: float  # same-day clusters at or above this are one voice
    window_similarity: float = 0.45  # cluster backend: windows at or above this are one voice

    def confidence(self, similarity: float) -> float:
        return float(1.0 / (1.0 + np.exp(-self.scale * (similarity - self.midpoint))))


# Starting points; tune on real data (see docs/DECISIONS.md).
CALIBRATIONS: dict[str, Calibration] = {
    "pyannote-community-1": Calibration(midpoint=0.40, scale=12.0, merge_similarity=0.55),
    "ecapa-voxceleb": Calibration(midpoint=0.35, scale=14.0, merge_similarity=0.50, window_similarity=0.40),
    "mfcc-stats": Calibration(midpoint=0.85, scale=30.0, merge_similarity=0.88, window_similarity=0.82),
}


class Embedder(Protocol):
    space: str

    def embed(self, windows: list[np.ndarray]) -> np.ndarray:
        """Return one L2-normalized embedding per window, shape (n, dim)."""
        ...

    def close(self) -> None: ...


class EcapaEmbedder:
    """SpeechBrain ECAPA-TDNN trained on VoxCeleb (Apache-2.0, not gated)."""

    space = "ecapa-voxceleb"

    def __init__(self, device: str = "cpu", cache_dir: str | None = None):
        from speechbrain.inference.speaker import EncoderClassifier

        self._model = EncoderClassifier.from_hparams(
            source="speechbrain/spkrec-ecapa-voxceleb",
            savedir=cache_dir,
            run_opts={"device": device},
        )
        self._device = device

    def embed(self, windows: list[np.ndarray]) -> np.ndarray:
        import torch

        out = []
        with torch.no_grad():
            for i in range(0, len(windows), 32):
                batch = windows[i:i + 32]
                n = max(len(w) for w in batch)
                wavs = torch.zeros(len(batch), n)
                lens = torch.zeros(len(batch))
                for j, w in enumerate(batch):
                    wavs[j, :len(w)] = torch.from_numpy(np.asarray(w, dtype=np.float32))
                    lens[j] = len(w) / n
                emb = self._model.encode_batch(wavs.to(self._device), lens.to(self._device))
                out.append(emb.squeeze(1).cpu().numpy())
        return l2_normalize(np.concatenate(out)) if out else np.zeros((0, 192), np.float32)

    def close(self) -> None:
        self._model = None


class MfccEmbedder:
    """Tiny, dependency-free voice signature (MFCC + pitch statistics).

    Far weaker than a neural model. It exists so the whole pipeline can run and be
    tested offline with no model downloads; do not use it for real days.
    """

    space = "mfcc-stats"

    def __init__(self, n_mels: int = 40, n_ceps: int = 20):
        n_fft = 512
        self.n_fft = n_fft
        self.n_ceps = n_ceps
        self._mel = _mel_filterbank(n_mels, n_fft, SAMPLE_RATE)
        k = np.arange(n_mels)
        self._dct = np.cos(np.pi / n_mels * (k[None, :] + 0.5) * np.arange(n_ceps)[:, None])
        self._window = np.hamming(400)

    def _features(self, audio: np.ndarray) -> np.ndarray:
        hop, win = 160, 400
        if len(audio) < win:
            audio = np.pad(audio, (0, win - len(audio)))
        n = 1 + (len(audio) - win) // hop
        idx = np.arange(win)[None, :] + hop * np.arange(n)[:, None]
        frames = audio[idx] * self._window
        power = np.abs(np.fft.rfft(frames, self.n_fft)) ** 2
        energy = power.sum(axis=1)
        keep = energy > np.percentile(energy, 30)  # ignore the quietest frames
        logmel = np.log(power[keep] @ self._mel.T + 1e-8)
        ceps = logmel @ self._dct.T
        spec = power[keep][:, : self.n_fft // 4]  # up to 4 kHz
        centroid = (spec * np.arange(spec.shape[1])).sum(1) / (spec.sum(1) + 1e-8)
        return np.concatenate([ceps[:, 1:], centroid[:, None] / 10.0], axis=1)

    def embed(self, windows: list[np.ndarray]) -> np.ndarray:
        rows = []
        for w in windows:
            f = self._features(np.asarray(w, dtype=np.float32))
            rows.append(np.concatenate([f.mean(0), f.std(0)]))
        if not rows:
            return np.zeros((0, 2 * self.n_ceps), np.float32)
        return l2_normalize(np.stack(rows))

    def close(self) -> None:
        pass


def _mel_filterbank(n_mels: int, n_fft: int, sr: int) -> np.ndarray:
    def hz_to_mel(f):
        return 2595.0 * np.log10(1.0 + f / 700.0)

    def mel_to_hz(m):
        return 700.0 * (10 ** (m / 2595.0) - 1.0)

    mels = np.linspace(hz_to_mel(0), hz_to_mel(sr / 2), n_mels + 2)
    bins = np.floor((n_fft + 1) * mel_to_hz(mels) / sr).astype(int)
    fb = np.zeros((n_mels, n_fft // 2 + 1))
    for i in range(1, n_mels + 1):
        lo, mid, hi = bins[i - 1], bins[i], bins[i + 1]
        for k in range(lo, mid):
            fb[i - 1, k] = (k - lo) / max(mid - lo, 1)
        for k in range(mid, hi):
            fb[i - 1, k] = (hi - k) / max(hi - mid, 1)
    return fb


def make_embedder(name: str, device: str = "cpu") -> Embedder:
    if name == "ecapa":
        return EcapaEmbedder(device=device)
    if name == "mfcc":
        return MfccEmbedder()
    raise ValueError(f"unknown embedder {name!r} (choose ecapa or mfcc)")
