"""Who spoke when, inside one session of silence-removed audio.

Two backends share one interface:
  * ``pyannote``: pyannote/speaker-diarization-community-1 (gated; needs HF_TOKEN).
  * ``cluster``: sliding-window speaker embeddings (ECAPA, or MFCC offline) plus
    agglomerative clustering. Needs no gated model.
Each returns speaker turns in session seconds plus one embedding per local speaker.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Protocol

import numpy as np

from .embedders import CALIBRATIONS, Calibration, Embedder, make_embedder
from .ingest import SAMPLE_RATE
from .store import l2_normalize
from .timeline import Session
from .transcribe import free_gpu_memory


@dataclass
class Turn:
    start: float
    end: float
    speaker: str  # label local to one session


@dataclass
class Diarization:
    turns: list[Turn]
    embeddings: dict[str, np.ndarray] = field(default_factory=dict)  # local label -> unit vector

    def speech_seconds(self) -> dict[str, float]:
        out: dict[str, float] = {}
        for t in self.turns:
            out[t.speaker] = out.get(t.speaker, 0.0) + (t.end - t.start)
        return out


class Diarizer(Protocol):
    name: str
    space: str

    @property
    def calibration(self) -> Calibration: ...

    def diarize(self, session: Session) -> Diarization: ...

    def close(self) -> None: ...


class PyannoteDiarizer:
    space = "pyannote-community-1"

    def __init__(self, model: str, token: str | None, device: str = "auto"):
        import torch
        from pyannote.audio import Pipeline

        if not token:
            raise RuntimeError(
                f"{model} is gated: accept its terms on Hugging Face, then set HF_TOKEN "
                "or put hf_token in <DAYBOOK_HOME>/secrets.toml"
            )
        self.name = f"pyannote:{model}"
        self._pipeline = Pipeline.from_pretrained(model, token=token)
        if self._pipeline is None:
            raise RuntimeError(f"Could not load {model}; check the token and that the terms are accepted.")
        if device == "auto":
            device = "cuda" if torch.cuda.is_available() else "cpu"
        self._pipeline.to(torch.device(device))

    @property
    def calibration(self) -> Calibration:
        return CALIBRATIONS[self.space]

    def diarize(self, session: Session) -> Diarization:
        import torch

        assert session.audio is not None
        waveform = torch.from_numpy(session.audio).unsqueeze(0)
        out = self._pipeline({"waveform": waveform, "sample_rate": SAMPLE_RATE})
        turns = [Turn(float(seg.start), float(seg.end), str(label))
                 for seg, _, label in out.exclusive_speaker_diarization.itertracks(yield_label=True)]
        embeddings: dict[str, np.ndarray] = {}
        if out.speaker_embeddings is not None:
            for i, label in enumerate(out.speaker_diarization.labels()):
                vec = np.asarray(out.speaker_embeddings[i], dtype=np.float32)
                if np.all(np.isfinite(vec)) and np.linalg.norm(vec) > 0:
                    embeddings[str(label)] = l2_normalize(vec)
        return Diarization(sorted(turns, key=lambda t: t.start), embeddings)

    def close(self) -> None:
        self._pipeline = None
        free_gpu_memory()


class ClusterDiarizer:
    """Window embeddings + average-linkage clustering, per session."""

    def __init__(self, embedder: Embedder, window: float = 1.5, hop: float = 0.75, min_window: float = 0.5):
        self.embedder = embedder
        self.space = embedder.space
        self.name = f"cluster:{embedder.space}"
        self.window, self.hop, self.min_window = window, hop, min_window

    @property
    def calibration(self) -> Calibration:
        return CALIBRATIONS[self.space]

    def _windows(self, session: Session) -> list[tuple[float, float]]:
        spans = []
        for p in session.pieces:
            s, e = p.session_start, p.session_end
            if e - s < self.min_window:
                continue
            if e - s <= self.window:
                spans.append((s, e))
                continue
            t = s
            while t + self.window < e:
                spans.append((t, t + self.window))
                t += self.hop
            spans.append((max(s, e - self.window), e))
        return spans

    def diarize(self, session: Session) -> Diarization:
        assert session.audio is not None
        spans = self._windows(session)
        if not spans:
            return Diarization([])
        clips = [session.audio[int(s * SAMPLE_RATE):int(e * SAMPLE_RATE)] for s, e in spans]
        emb = self.embedder.embed(clips)
        labels = cluster_embeddings(emb, self.calibration.window_similarity)
        turns = windows_to_turns(spans, labels, [(p.session_start, p.session_end) for p in session.pieces])
        embeddings = {}
        for lab in sorted(set(labels)):
            embeddings[f"L{lab}"] = l2_normalize(emb[labels == lab].mean(0))
        return Diarization(turns, embeddings)

    def close(self) -> None:
        self.embedder.close()
        free_gpu_memory()


def cluster_embeddings(emb: np.ndarray, similarity: float) -> np.ndarray:
    """Average-linkage clustering on cosine distance; returns labels 0..k-1."""
    if len(emb) == 0:
        return np.zeros(0, dtype=int)
    if len(emb) == 1:
        return np.zeros(1, dtype=int)
    from scipy.cluster.hierarchy import fcluster, linkage

    z = linkage(emb, method="average", metric="cosine")
    raw = fcluster(z, t=1.0 - similarity, criterion="distance")
    # Renumber by first appearance so labels are stable and start at 0.
    order: dict[int, int] = {}
    return np.array([order.setdefault(int(r), len(order)) for r in raw], dtype=int)


def windows_to_turns(
    spans: list[tuple[float, float]], labels: np.ndarray, pieces: list[tuple[float, float]]
) -> list[Turn]:
    """Give each moment the label of the window whose centre is nearest, then merge runs."""
    centers = np.array([(s + e) / 2 for s, e in spans])
    turns: list[Turn] = []
    for ps, pe in pieces:
        inside = np.where((centers >= ps) & (centers <= pe))[0]
        if len(inside) == 0:
            continue
        c = centers[inside]
        bounds = [ps] + [float((a + b) / 2) for a, b in zip(c[:-1], c[1:])] + [pe]
        for k, idx in enumerate(inside):
            lab = f"L{labels[idx]}"
            s, e = bounds[k], bounds[k + 1]
            if turns and turns[-1].speaker == lab and abs(turns[-1].end - s) < 1e-6:
                turns[-1].end = e
            else:
                turns.append(Turn(s, e, lab))
    return turns


def make_diarizer(kind: str, *, embedder: str = "ecapa", model: str = "", token: str | None = None,
                  device: str = "auto") -> Diarizer:
    if kind == "auto":
        kind = "pyannote" if token else "cluster"
    if kind == "pyannote":
        return PyannoteDiarizer(model, token, device)
    if kind == "cluster":
        dev = device
        if dev == "auto":
            try:
                import torch

                dev = "cuda" if torch.cuda.is_available() else "cpu"
            except ImportError:
                dev = "cpu"
        return ClusterDiarizer(make_embedder(embedder, dev))
    raise ValueError(f"unknown diarizer {kind!r} (choose auto, pyannote or cluster)")
