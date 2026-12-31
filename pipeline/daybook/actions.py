"""User actions that touch several stores at once: naming voices, blocking voices,
forgetting people, and retention (prune)."""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

from . import transcript as tx
from .config import Config
from .embedders import CALIBRATIONS
from .ingest import AUDIO_EXTENSIONS, parse_watch_timestamp
from .store import Store
from .voiceprints import VoiceprintStore
from .whos_this import WhosThis

log = logging.getLogger("daybook")


class Daybook:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        self.store = Store(cfg.home)
        self.people = VoiceprintStore(self.store.voiceprints_dir, cfg.max_clips_per_person)
        self.queue = WhosThis(self.store.whos_this_dir)

    # ---- helpers --------------------------------------------------------------
    def _edit_occurrences(self, item: dict, fn) -> None:
        for occ in item["occurrences"]:
            path = self.store.transcript_path(occ["day"])
            if path.exists():
                data = tx.load(path)
                fn(data, occ["speaker"])
                tx.save(path, data)

    def _require(self, item_id: str) -> dict:
        item = self.queue.get(item_id)
        if item is None:
            raise KeyError(f"No Who's this? item {item_id!r} (it may have expired)")
        return item

    # ---- Who's this? ------------------------------------------------------------
    def name(self, item_id: str, person: str) -> list[str]:
        """Confirm an unknown voice as ``person``. Returns ids of all items resolved
        (this one plus pending items that now match the person confidently)."""
        item = self._require(item_id)
        emb = self.queue.embedding(item_id)
        self.people.add_clip(person, item["space"], emb)
        self._edit_occurrences(item, lambda d, s: tx.set_speaker(d, s, person=person, confidence=1.0,
                                                                  status="known"))
        self.queue.remove(item_id)
        resolved = [item_id]
        for other_id, other in list(self.queue.items().items()):
            cal = CALIBRATIONS.get(other["space"])
            if cal is None:
                continue
            m = self.people.match(self.queue.embedding(other_id), other["space"], cal,
                                  self.cfg.match_confidence, self.cfg.ambiguity_margin)
            if m.name and m.name.casefold() == person.strip().casefold():
                self._edit_occurrences(other, lambda d, s, c=m.confidence: tx.set_speaker(
                    d, s, person=m.name, confidence=c, status="known"))
                self.queue.remove(other_id)
                resolved.append(other_id)
        return resolved

    def block(self, item_id: str, kind: str, remember_voice: bool = True) -> float:
        """Mark a voice as TV or never-keep: drop its text everywhere it was heard,
        delete the item, and (by default) remember the voice so future matches drop too."""
        item = self._require(item_id)
        if remember_voice:
            self.people.add_block(kind, item["space"], self.queue.embedding(item_id))
        dropped = 0.0

        def drop(data: dict, speaker: str) -> None:
            nonlocal dropped
            dropped += tx.drop_speaker(data, speaker, kind)

        self._edit_occurrences(item, drop)
        self.queue.remove(item_id)
        return dropped

    # ---- people -----------------------------------------------------------------
    def forget_person(self, person: str, drop_text: bool = False) -> bool:
        pid = self.people.forget(person)
        if pid is None:
            return False
        for path in self.store.all_transcripts():
            data = tx.load(path)
            if tx.forget_person(data, person, drop_text):
                tx.save(path, data)
        self.queue.clear_suggestions(person)
        return True

    # ---- retention ----------------------------------------------------------------
    def prune(self, now: datetime | None = None, dry_run: bool = False) -> dict:
        now = now or datetime.now(timezone.utc)
        report = PruneReport()
        if dry_run:
            cutoff = now - timedelta(days=self.cfg.whos_this_days)
            report.whos_this = [i for i, it in self.queue.items().items()
                                if datetime.fromisoformat(it["added_at"]) <= cutoff]
        else:
            report.whos_this = self.queue.expire(self.cfg.whos_this_days, now)
        report.audio = expired_audio(self.cfg.audio_root, self.cfg.raw_audio_days, now)
        from .vault import Vault

        vault = Vault.from_config(self.cfg)
        expired_vault = vault.expired(now)
        expired_places = vault.expired_places(now)
        kept = sum(1 for e in vault.entries() if vault.is_kept(e))
        if not dry_run:
            for p in report.audio:
                p.unlink(missing_ok=True)
            vault.delete(expired_vault)
            for p in expired_places:
                p.unlink(missing_ok=True)
        return {"whos_this_expired": report.whos_this,
                "audio_deleted": [str(p) for p in report.audio] + [str(e.path) for e in expired_vault],
                "places_deleted": [str(p) for p in expired_places],
                "kept": kept, "dry_run": dry_run}


@dataclass
class PruneReport:
    whos_this: list[str] = field(default_factory=list)
    audio: list[Path] = field(default_factory=list)


def expired_audio(root: Path, days: int, now: datetime) -> list[Path]:
    """Audio files under ``root`` recorded more than ``days`` days ago.

    Recording time comes from the watch filename when present, else the file's mtime.
    Only ``root`` is ever touched; ``days <= 0`` disables audio pruning.
    """
    if days <= 0 or not root.exists():
        return []
    cutoff = now - timedelta(days=days)
    out = []
    for p in root.rglob("*"):
        if not p.is_file() or p.suffix.lower() not in AUDIO_EXTENSIONS:
            continue
        when = parse_watch_timestamp(p.name) or datetime.fromtimestamp(p.stat().st_mtime, tz=timezone.utc)
        if when <= cutoff:
            out.append(p)
    return sorted(out)
