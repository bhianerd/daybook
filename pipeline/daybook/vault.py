"""Encrypted raw-audio vault on this PC, kept 30 days unless marked "keep".

Layout under ``<DAYBOOK_HOME>/vault``::

    2026-12-30/daybook-20261230T190012Z-0042.m4a.dbk   one file per recording, AES-256-GCM
    keep.json                                         time windows and files to keep forever

Each ``.dbk`` file is ``b"DBK1" + 12-byte nonce + ciphertext``; the file name is bound
in as associated data, so a file renamed or swapped with another won't decrypt.

The 32-byte key lives in ``<DAYBOOK_HOME>/keys/audio.key``. On Windows it is wrapped
with DPAPI, so it only opens for the same Windows account on this PC: copying the
Daybook folder (or a NAS backup of it) to another machine gives unreadable audio.
Losing the key (or the Windows account) loses the audio, which is the point.

"Keep" marks come from ``daybook keep`` on the PC or from the watch's "Keep this
conversation" button, which sends a small ``keep-*.json`` file along with the audio.
"""

from __future__ import annotations

import ctypes
import hashlib
import json
import os
import sys
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterator

from .ingest import AUDIO_EXTENSIONS, parse_watch_timestamp
from .store import write_json

MAGIC = b"DBK1"
SUFFIX = ".dbk"
KEEP_FILE_PREFIX = "keep-"


# ---- key -------------------------------------------------------------------------

class _Blob(ctypes.Structure):
    _fields_ = [("cbData", ctypes.c_uint32), ("pbData", ctypes.POINTER(ctypes.c_char))]


def _dpapi(data: bytes, protect: bool) -> bytes:
    """Windows CryptProtectData / CryptUnprotectData for the current user."""
    crypt32 = ctypes.windll.crypt32  # type: ignore[attr-defined]
    kernel32 = ctypes.windll.kernel32  # type: ignore[attr-defined]
    buf = ctypes.create_string_buffer(data, len(data))
    src = _Blob(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char)))
    out = _Blob()
    fn = crypt32.CryptProtectData if protect else crypt32.CryptUnprotectData
    ok = fn(ctypes.byref(src), None, None, None, None, 0x1, ctypes.byref(out))  # 0x1 = no UI
    if not ok:
        raise OSError("Windows couldn't " + ("protect" if protect else "open") + " the Daybook audio key")
    try:
        return ctypes.string_at(out.pbData, out.cbData)
    finally:
        kernel32.LocalFree(out.pbData)


def load_or_create_key(home: Path) -> bytes:
    path = home / "keys" / "audio.key"
    windows = sys.platform == "win32"
    if path.exists():
        raw = path.read_bytes()
        if raw.startswith(b"DPAPI"):
            return _dpapi(raw[5:], protect=False)
        if raw.startswith(b"PLAIN") and len(raw) == 37:
            return raw[5:]
        raise ValueError(f"{path} isn't a Daybook audio key")
    key = os.urandom(32)
    path.parent.mkdir(parents=True, exist_ok=True)
    data = b"DPAPI" + _dpapi(key, protect=True) if windows else b"PLAIN" + key
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    try:
        os.chmod(tmp, 0o600)
    except OSError:
        pass
    tmp.replace(path)
    return key


# ---- encryption --------------------------------------------------------------------

def _aesgcm(key: bytes):
    try:
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    except ImportError as e:  # pragma: no cover - dependency is in pyproject
        raise RuntimeError("Install the 'cryptography' package (pip install cryptography)") from e
    return AESGCM(key)


def encrypt_bytes(key: bytes, name: str, data: bytes) -> bytes:
    nonce = os.urandom(12)
    return MAGIC + nonce + _aesgcm(key).encrypt(nonce, data, name.encode())


def decrypt_bytes(key: bytes, name: str, blob: bytes) -> bytes:
    if not blob.startswith(MAGIC) or len(blob) < 4 + 12 + 16:
        raise ValueError(f"{name}: not a Daybook vault file")
    nonce, ct = blob[4:16], blob[16:]
    return _aesgcm(key).decrypt(nonce, ct, name.encode())


# ---- keep marks ----------------------------------------------------------------------

@dataclass(frozen=True)
class KeepWindow:
    start: datetime
    end: datetime
    note: str = ""
    source: str = "pc"

    def covers(self, start: datetime, end: datetime) -> bool:
        return start < self.end and end > self.start


def _iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def _parse(s: str) -> datetime:
    dt = datetime.fromisoformat(s.replace("Z", "+00:00"))
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


# ---- the vault ------------------------------------------------------------------------

@dataclass
class VaultEntry:
    path: Path  # the .dbk file
    name: str  # original file name, e.g. daybook-...-0042.m4a
    start: datetime
    duration: float | None


class Vault:
    def __init__(self, home: Path, keep_days: int = 30):
        self.home = home
        self.root = home / "vault"
        self.keep_days = keep_days
        self.root.mkdir(parents=True, exist_ok=True)
        self._key: bytes | None = None

    @property
    def key(self) -> bytes:
        if self._key is None:
            self._key = load_or_create_key(self.home)
        return self._key

    # -- keep marks --
    @property
    def keep_path(self) -> Path:
        return self.root / "keep.json"

    def _keep_data(self) -> dict:
        if self.keep_path.exists():
            return json.loads(self.keep_path.read_text(encoding="utf-8"))
        return {"windows": [], "files": []}

    def keep_windows(self) -> list[KeepWindow]:
        return [KeepWindow(_parse(w["start"]), _parse(w["end"]), w.get("note", ""), w.get("source", "pc"))
                for w in self._keep_data()["windows"]]

    def kept_files(self) -> set[str]:
        return set(self._keep_data()["files"])

    def add_keep_window(self, start: datetime, end: datetime, note: str = "", source: str = "pc") -> None:
        if end <= start:
            raise ValueError("A keep window has to end after it starts")
        data = self._keep_data()
        w = {"start": _iso(start), "end": _iso(end), "note": note, "source": source}
        if w not in data["windows"]:
            data["windows"].append(w)
        write_json(self.keep_path, data)

    def keep_file(self, name: str) -> None:
        data = self._keep_data()
        if name not in data["files"]:
            data["files"].append(name)
        write_json(self.keep_path, data)

    def unkeep(self, start: datetime, end: datetime) -> int:
        """Removes keep windows that overlap start..end and file marks inside it. Returns how many."""
        data = self._keep_data()
        before = len(data["windows"]) + len(data["files"])
        data["windows"] = [w for w in data["windows"]
                           if not KeepWindow(_parse(w["start"]), _parse(w["end"])).covers(start, end)]
        data["files"] = [n for n in data["files"]
                         if not ((t := parse_watch_timestamp(n)) and start <= t < end)]
        write_json(self.keep_path, data)
        return before - len(data["windows"]) - len(data["files"])

    def is_kept(self, e: VaultEntry) -> bool:
        if e.name in self.kept_files():
            return True
        end = e.start + timedelta(seconds=e.duration or 0)
        return any(w.covers(e.start, max(end, e.start + timedelta(seconds=1))) for w in self.keep_windows())

    # -- files --
    def entries(self) -> list[VaultEntry]:
        out = []
        index = self._index()
        for p in sorted(self.root.rglob("*" + SUFFIX)):
            name = p.name[: -len(SUFFIX)]
            info = index.get(name, {})
            start = _parse(info["start"]) if "start" in info else (
                parse_watch_timestamp(name) or datetime.fromtimestamp(p.stat().st_mtime, tz=timezone.utc))
            out.append(VaultEntry(p, name, start, info.get("duration")))
        return out

    @property
    def _index_path(self) -> Path:
        return self.root / "index.json"

    def _index(self) -> dict:
        if self._index_path.exists():
            return json.loads(self._index_path.read_text(encoding="utf-8"))
        return {}

    def add(self, source: Path, start: datetime | None = None, duration: float | None = None) -> Path:
        """Encrypts ``source`` into the vault and checks it decrypts to the same bytes.
        Does not touch ``source``; the caller deletes it once this returns."""
        name = source.name
        data = source.read_bytes()
        start = start or parse_watch_timestamp(name) or datetime.fromtimestamp(source.stat().st_mtime, tz=timezone.utc)
        day = start.astimezone().strftime("%Y-%m-%d")
        dest = self.root / day / (name + SUFFIX)
        dest.parent.mkdir(parents=True, exist_ok=True)
        blob = encrypt_bytes(self.key, name, data)
        tmp = dest.with_name(dest.name + ".tmp")
        tmp.write_bytes(blob)
        if hashlib.sha256(decrypt_bytes(self.key, name, tmp.read_bytes())).digest() != hashlib.sha256(data).digest():
            tmp.unlink(missing_ok=True)
            raise IOError(f"{name}: encrypted copy didn't check out; the original was left alone")
        tmp.replace(dest)
        index = self._index()
        index[name] = {"start": _iso(start), **({"duration": duration} if duration else {})}
        write_json(self._index_path, index)
        return dest

    def find(self, name: str) -> VaultEntry | None:
        return next((e for e in self.entries() if e.name == name), None)

    @contextmanager
    def opened(self, entries: list[VaultEntry]) -> Iterator[Path]:
        """Decrypts entries into a private temporary folder that is deleted afterwards."""
        tmp_root = self.home / "tmp"
        tmp_root.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=tmp_root) as d:
            folder = Path(d)
            for e in entries:
                (folder / e.name).write_bytes(decrypt_bytes(self.key, e.name, e.path.read_bytes()))
            yield folder

    def day_entries(self, day: str) -> list[VaultEntry]:
        return [e for e in self.entries() if e.path.parent.name == day]

    def expired(self, now: datetime | None = None) -> list[VaultEntry]:
        """Recordings older than ``keep_days`` that aren't marked keep."""
        if self.keep_days <= 0:
            return []
        cutoff = (now or datetime.now(timezone.utc)) - timedelta(days=self.keep_days)
        return [e for e in self.entries() if e.start <= cutoff and not self.is_kept(e)]

    def delete(self, entries: list[VaultEntry]) -> None:
        index = self._index()
        for e in entries:
            e.path.unlink(missing_ok=True)
            index.pop(e.name, None)
        write_json(self._index_path, index)
        for d in self.root.iterdir():
            if d.is_dir() and not any(d.iterdir()):
                d.rmdir()


def import_folder(vault: Vault, folder: Path, keep_source: bool = False) -> dict:
    """Moves a folder of recordings (e.g. what the iPhone saved) into the vault.

    Audio files are encrypted and checked, then the plain copy is deleted unless
    ``keep_source``. ``keep-*.json`` files from the watch become keep windows.
    """
    imported, keeps, skipped = [], 0, []
    for p in sorted(folder.iterdir()):
        if not p.is_file():
            continue
        if p.name.startswith(KEEP_FILE_PREFIX) and p.suffix == ".json":
            try:
                mark = json.loads(p.read_text(encoding="utf-8"))
                vault.add_keep_window(_parse(mark["from"]), _parse(mark["to"]),
                                      note=str(mark.get("note", ""))[:200], source="watch")
                keeps += 1
                if not keep_source:
                    p.unlink()
            except (ValueError, KeyError, json.JSONDecodeError):
                skipped.append(p.name)
            continue
        if p.suffix.lower() not in AUDIO_EXTENSIONS:
            continue
        if vault.find(p.name):
            skipped.append(p.name)  # already in the vault
            continue
        vault.add(p)
        imported.append(p.name)
        if not keep_source:
            p.unlink()
    return {"imported": imported, "keep_marks": keeps, "skipped": skipped}
