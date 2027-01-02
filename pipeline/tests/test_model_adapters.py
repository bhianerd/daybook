"""Checks our handling of pyannote 4's DiarizeOutput without the gated model."""

from datetime import datetime, timezone

import numpy as np
import pytest

pytest.importorskip("pyannote.audio")
from pyannote.audio.pipelines.speaker_diarization import DiarizeOutput  # noqa: E402
from pyannote.core import Annotation, Segment  # noqa: E402

from daybook.diarize import PyannoteDiarizer  # noqa: E402
from daybook.timeline import Piece, Session  # noqa: E402


class FakePipeline:
    def __init__(self):
        self.seen = None

    def __call__(self, file):
        self.seen = file
        full, excl = Annotation(), Annotation()
        full[Segment(0.0, 4.0)] = "SPEAKER_00"
        full[Segment(3.5, 8.0)] = "SPEAKER_01"
        full[Segment(8.0, 8.4)] = "SPEAKER_02"
        excl[Segment(0.0, 3.5)] = "SPEAKER_00"
        excl[Segment(3.5, 8.0)] = "SPEAKER_01"
        excl[Segment(8.0, 8.4)] = "SPEAKER_02"
        emb = np.array([[3.0, 4.0], [0.0, 2.0], [np.nan, np.nan]])  # too-short speakers come back NaN
        return DiarizeOutput(full, excl, emb)


def test_pyannote_output_is_mapped():
    d = PyannoteDiarizer.__new__(PyannoteDiarizer)
    d.name = "pyannote:test"
    d._pipeline = FakePipeline()
    session = Session(0, [Piece(0.0, "f000", 0.0, 9.0, datetime(2026, 12, 30, tzinfo=timezone.utc))],
                      np.zeros(9 * 16000, np.float32))
    out = d.diarize(session)
    assert d._pipeline.seen["sample_rate"] == 16000 and tuple(d._pipeline.seen["waveform"].shape) == (1, 9 * 16000)
    assert [(t.speaker, t.start, t.end) for t in out.turns] == [
        ("SPEAKER_00", 0.0, 3.5), ("SPEAKER_01", 3.5, 8.0), ("SPEAKER_02", 8.0, 8.4)]
    assert set(out.embeddings) == {"SPEAKER_00", "SPEAKER_01"}
    assert np.allclose(out.embeddings["SPEAKER_00"], [0.6, 0.8])


class FakeEncoder:
    """Mimics SpeechBrain EncoderClassifier.encode_batch: (batch, 1, dim)."""

    def encode_batch(self, wavs, wav_lens):
        import torch

        n = (wav_lens * wavs.shape[1]).round().long()
        rows = [torch.stack([w[:k].mean(), w[:k].std(), torch.tensor(float(k))]) for w, k in zip(wavs, n)]
        return torch.stack(rows).unsqueeze(1)


def test_ecapa_embedder_batches_and_normalizes():
    pytest.importorskip("torch")
    from daybook.embedders import EcapaEmbedder

    e = EcapaEmbedder.__new__(EcapaEmbedder)
    e._model, e._device = FakeEncoder(), "cpu"
    windows = [np.ones(16000, np.float32) * (i + 1) for i in range(40)] + [np.ones(8000, np.float32)]
    out = e.embed(windows)
    assert out.shape == (41, 3)
    assert np.allclose(np.linalg.norm(out, axis=1), 1.0)
    # Padding must not leak into short windows: length feature reflects the real 8000 samples.
    assert out[-1, 2] / out[-1, 0] == pytest.approx(8000.0)
