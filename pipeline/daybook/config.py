"""Configuration: where data lives, which models to use, and thresholds.

The data root (``DAYBOOK_HOME``, default ``~/Daybook``) holds everything personal:
raw audio, transcripts, voiceprints and the "Who's this?" list. It is never inside
the git repo. Optional overrides go in ``<home>/config.toml``; the Hugging Face
token comes from ``HF_TOKEN`` or ``<home>/secrets.toml`` (``hf_token = "..."``).
"""

from __future__ import annotations

import os
import tomllib
from dataclasses import dataclass, field, fields
from pathlib import Path


def default_home() -> Path:
    env = os.environ.get("DAYBOOK_HOME")
    if env:
        return Path(env).expanduser()
    return Path.home() / "Daybook"


@dataclass
class Config:
    home: Path = field(default_factory=default_home)
    # Folder of raw audio that `prune` may delete from (input folders elsewhere are never touched).
    audio_dir: Path | None = None
    # Where the encrypted raw-audio vault lives, e.g. the NAS share "Z:/daybook" (default <home>/vault).
    vault_dir: Path | None = None

    # Speech recognition
    asr_model: str = "auto"  # auto -> large-v3-turbo on CUDA, small on CPU
    device: str = "auto"  # auto | cuda | cpu
    compute_type: str = "auto"  # auto -> int8_float16 on CUDA, int8 on CPU
    language: str | None = None  # None = autodetect (each 30 s window, so Telugu/English mixes work)
    polish: str = "codex"  # codex: Codex CLI cleans up and translates Telugu segments' text | off
    beam_size: int = 5

    # Speaker separation
    diarizer: str = "auto"  # auto | pyannote | cluster
    embedder: str = "ecapa"  # for the cluster backend: ecapa | mfcc
    pyannote_model: str = "pyannote/speaker-diarization-community-1"

    # Voiceprints
    match_confidence: float = 0.80  # below this a speaker stays unknown
    ambiguity_margin: float = 0.05  # cosine gap needed between best and 2nd-best person
    suggest_confidence: float = 0.40  # unknowns above this get a "Is this X?" hint
    block_confidence: float = 0.50  # TV / never-keep voices are dropped at a lower bar (privacy first)
    max_clips_per_person: int = 50
    min_speaker_seconds: float = 3.0  # shorter unknown speakers are not queued

    # Processing
    session_minutes: float = 30.0  # speech is processed in blocks of at most this length
    vad_threshold: float = 0.5
    min_silence_ms: int = 1000
    speech_pad_ms: int = 200
    timezone: str | None = None  # None = this computer's local zone

    # Retention
    whos_this_days: int = 7
    raw_audio_days: int = 30

    @property
    def audio_root(self) -> Path:
        return self.audio_dir or (self.home / "audio")

    def hf_token(self) -> str | None:
        token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGINGFACE_TOKEN")
        if token:
            return token.strip()
        secrets = self.home / "secrets.toml"
        if secrets.exists():
            data = tomllib.loads(secrets.read_text(encoding="utf-8"))
            value = data.get("hf_token")
            if value:
                return str(value).strip()
        return None


def load_config(home: Path | None = None) -> Config:
    cfg = Config(home=(home or default_home()).expanduser())
    path = cfg.home / "config.toml"
    if path.exists():
        data = tomllib.loads(path.read_text(encoding="utf-8"))
        known = {f.name for f in fields(Config)}
        unknown = set(data) - known
        if unknown:
            raise ValueError(f"Unknown keys in {path}: {', '.join(sorted(unknown))}")
        for key, value in data.items():
            if key in ("home", "audio_dir", "vault_dir") and value is not None:
                value = Path(value).expanduser()
            setattr(cfg, key, value)
    return cfg
