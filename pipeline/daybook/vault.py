"""Raw-audio vault, kept 30 days unless marked "keep".

Since iPhone build 16 the vault is normally the daybook folder on the NAS, holding plain
audio the iPhone uploaded: ``2027-01-01/14-05-32_UTC-0600.m4a`` (a folder per local day,
the local start time and its UTC offset), plain ``context/context-<day>.json`` and
``places/<day>/place-<time>Z.json``. The NAS account's password is what protects them;
nothing here needs a key or pairing for those files. The encrypted formats below are
still read, for audio imported on the PC and for anything an older iPhone build locked.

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

The vault can live on the NAS (``vault_dir`` in config.toml). Then the iPhone uploads
straight to it, sealing each file to this PC's public key (``.dbk2``: X25519 + HKDF +
AES-256-GCM), so the NAS and the network only ever see ciphertext and only this PC can
open the audio. The public key sits in the vault as ``daybook-public-key.txt`` for the
iPhone to fetch; the private key never leaves ``<DAYBOOK_HOME>/keys``. The phone drops
keep marks into ``keeps/``. ``nas/prune_nas.py`` can run the 30-day delete on the NAS
itself without any key.
"""

from __future__ import annotations

import ctypes
import hashlib
import json
import logging
import re
import os
import sys
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Iterator

from .ingest import AUDIO_EXTENSIONS, parse_nas_name, parse_watch_timestamp
from .store import write_json

MAGIC = b"DBK1"
log = logging.getLogger(__name__)

SEALED_MAGIC = b"DBK2"
SUFFIX = ".dbk"
SEALED_SUFFIX = ".dbk2"
KEEP_FILE_PREFIX = "keep-"
PUBLIC_KEY_FILE = "daybook-public-key.txt"
# Places the iPhone logged (Core Location visits), sealed like audio, kept under places/<day>/.
PLACE_PREFIX = "place-"
PLACES_DIR = "places"
CONTEXT_DIR = "context"
CONTEXT_NAME = re.compile(r"^context-(\d{4}-\d{2}-\d{2})\.json(\.dbk2)?$")
PLACE_NAME = re.compile(r"^place-(\d{8}T\d{6})Z\.json(\.dbk2)?$")
HKDF_INFO = b"daybook-audio-v1"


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


def load_or_create_key(home: Path, filename: str = "audio.key") -> bytes:
    path = home / "keys" / filename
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


def store_key(home: Path, filename: str, key: bytes) -> Path:
    """Saves a key the same way load_or_create_key does (DPAPI on Windows). An existing
    key file is kept beside it as <name>.replaced-<time>, never overwritten."""
    path = home / "keys" / filename
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists():
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        path.replace(path.with_name(f"{path.name}.replaced-{stamp}"))
    data = b"DPAPI" + _dpapi(key, protect=True) if sys.platform == "win32" else b"PLAIN" + key
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    try:
        os.chmod(tmp, 0o600)
    except OSError:
        pass
    tmp.replace(path)
    return path


# ---- pairing with the iPhone ---------------------------------------------------------
# The iPhone makes the recording key. To give it to this PC once, it writes the key to the
# NAS locked with a one-time code (PBKDF2-SHA256 then AES-256-GCM); `daybook pair CODE`
# opens it here. Matches Phone/RecordingKey.swift pairingFile.

KEY_TRANSFER_FILE = "daybook-key-transfer.dbkx"
KEY_TRANSFER_AAD = b"daybook-key-transfer-v1"


def normalize_code(code: str) -> str:
    """Capitals, no dashes or spaces; O read as 0 and I/L as 1 (Crockford base32)."""
    c = "".join(code.upper().split()).replace("-", "")
    return c.replace("O", "0").replace("I", "1").replace("L", "1")


def make_key_transfer(private: bytes, code: str, iterations: int = 600_000) -> bytes:
    """What the iPhone writes, here for tests."""
    import base64
    import hashlib
    import json

    salt = os.urandom(16)
    k = hashlib.pbkdf2_hmac("sha256", normalize_code(code).encode(), salt, iterations, 32)
    nonce = os.urandom(12)
    ct = _aesgcm(k).encrypt(nonce, private, KEY_TRANSFER_AAD)
    return json.dumps({"v": 1, "kdf": "pbkdf2-sha256", "iter": iterations,
                       "salt": base64.b64encode(salt).decode(), "nonce": base64.b64encode(nonce).decode(),
                       "ct": base64.b64encode(ct).decode(), "fp": fingerprint(public_key_bytes(private))},
                      sort_keys=True).encode()


def open_key_transfer(blob: bytes, code: str) -> bytes:
    """The iPhone's recording key from a pairing file. Raises ValueError on a wrong code."""
    import base64
    import hashlib
    import json

    from cryptography.exceptions import InvalidTag

    f = json.loads(blob)
    if f.get("v") != 1 or f.get("kdf") != "pbkdf2-sha256":
        raise ValueError("this pairing file is from a newer Daybook; update the pipeline")
    k = hashlib.pbkdf2_hmac("sha256", normalize_code(code).encode(), base64.b64decode(f["salt"]), int(f["iter"]), 32)
    try:
        private = _aesgcm(k).decrypt(base64.b64decode(f["nonce"]), base64.b64decode(f["ct"]), KEY_TRANSFER_AAD)
    except InvalidTag:
        raise ValueError("that code doesn't open the pairing file; check it on the iPhone") from None
    if len(private) != 32 or fingerprint(public_key_bytes(private)) != f.get("fp"):
        raise ValueError("the pairing file is damaged")
    return private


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


# ---- sealed files from the iPhone (public-key encryption) -----------------------------

def _x25519():
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
    return X25519PrivateKey, X25519PublicKey


def public_key_bytes(private: bytes) -> bytes:
    from cryptography.hazmat.primitives import serialization
    priv_cls, _ = _x25519()
    return priv_cls.from_private_bytes(private).public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw)


def fingerprint(public: bytes) -> str:
    """Short code to compare on the PC and the iPhone, e.g. 3F9A-1C22-7B0E."""
    h = hashlib.sha256(public).hexdigest()[:12].upper()
    return "-".join(h[i:i + 4] for i in range(0, 12, 4))


def _sealed_key(shared: bytes, eph_pub: bytes, recipient_pub: bytes, name: str) -> bytes:
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.kdf.hkdf import HKDF
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=eph_pub + recipient_pub,
                info=HKDF_INFO + b"|" + name.encode()).derive(shared)


def seal_bytes(recipient_pub: bytes, name: str, data: bytes) -> bytes:
    """What the iPhone does (CryptoKit), here for tests: DBK2 + eph pub + nonce + ciphertext."""
    from cryptography.hazmat.primitives import serialization
    priv_cls, pub_cls = _x25519()
    eph = priv_cls.generate()
    eph_pub = eph.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    shared = eph.exchange(pub_cls.from_public_bytes(recipient_pub))
    nonce = os.urandom(12)
    key = _sealed_key(shared, eph_pub, recipient_pub, name)
    return SEALED_MAGIC + eph_pub + nonce + _aesgcm(key).encrypt(nonce, data, name.encode())


def open_sealed(private: bytes, name: str, blob: bytes) -> bytes:
    if not blob.startswith(SEALED_MAGIC) or len(blob) < 4 + 32 + 12 + 16:
        raise ValueError(f"{name}: not a sealed Daybook file")
    priv_cls, pub_cls = _x25519()
    eph_pub, nonce, ct = blob[4:36], blob[36:48], blob[48:]
    priv = priv_cls.from_private_bytes(private)
    shared = priv.exchange(pub_cls.from_public_bytes(eph_pub))
    key = _sealed_key(shared, eph_pub, public_key_bytes(private), name)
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
    def __init__(self, home: Path, keep_days: int = 30, root: Path | None = None):
        self.home = home
        self.root = root or home / "vault"
        self.keep_days = keep_days
        self.root.mkdir(parents=True, exist_ok=True)
        self._key: bytes | None = None
        self._private: bytes | None = None

    @classmethod
    def from_config(cls, cfg) -> "Vault":
        return cls(cfg.home, cfg.raw_audio_days, cfg.vault_dir)

    @property
    def key(self) -> bytes:
        if self._key is None:
            self._key = load_or_create_key(self.home)
        return self._key

    @property
    def private_key(self) -> bytes:
        """This PC's X25519 key for files the iPhone seals. Created on first use."""
        if self._private is None:
            self._private = load_or_create_key(self.home, "nas-x25519.key")
        return self._private

    def pair(self, code: str) -> str:
        """Takes the iPhone's recording key from the pairing file on the NAS, keeps it as
        this PC's key, deletes the file and returns the key code to compare with the iPhone."""
        path = self.root / KEY_TRANSFER_FILE
        if not path.exists():
            raise FileNotFoundError(f"no pairing file at {path}: tap Pair your PC in the iPhone app first")
        private = open_key_transfer(path.read_bytes(), code)
        store_key(self.home, "nas-x25519.key", private)
        self._private = private
        path.unlink()
        return fingerprint(public_key_bytes(private))

    def publish_public_key(self) -> tuple[Path, str]:
        """Writes this PC's public key into the vault for the iPhone. Returns (path, fingerprint)."""
        import base64

        pub = public_key_bytes(self.private_key)
        fp = fingerprint(pub)
        path = self.root / PUBLIC_KEY_FILE
        path.write_text(f"daybook-x25519 {base64.b64encode(pub).decode()} {fp}\n", encoding="utf-8")
        return path, fp

    def decrypt(self, e: "VaultEntry") -> bytes:
        """The audio of an entry: as it is for a plain file, opened for an encrypted one."""
        blob = e.path.read_bytes()
        if e.path.suffix not in (SUFFIX, SEALED_SUFFIX):
            return blob
        if blob.startswith(SEALED_MAGIC):
            return open_sealed(self.private_key, e.name, blob)
        return decrypt_bytes(self.key, e.name, blob)

    # -- keep marks --
    @property
    def keep_path(self) -> Path:
        return self.root / "keep.json"

    def _keep_data(self) -> dict:
        if self.keep_path.exists():
            return json.loads(self.keep_path.read_text(encoding="utf-8"))
        return {"windows": [], "files": []}

    def keep_windows(self) -> list[KeepWindow]:
        out = [KeepWindow(_parse(w["start"]), _parse(w["end"]), w.get("note", ""), w.get("source", "pc"))
               for w in self._keep_data()["windows"]]
        # Marks the iPhone dropped straight into the vault on the NAS.
        keeps = self.root / "keeps"
        if keeps.is_dir():
            for p in sorted(keeps.glob(KEEP_FILE_PREFIX + "*.json")):
                try:
                    m = json.loads(p.read_text(encoding="utf-8"))
                    out.append(KeepWindow(_parse(m["from"]), _parse(m["to"]), str(m.get("note", ""))[:200], "watch"))
                except (ValueError, KeyError, json.JSONDecodeError, OSError):
                    continue
        return out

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
        removed = before - len(data["windows"]) - len(data["files"])
        keeps = self.root / "keeps"
        if keeps.is_dir():
            for p in keeps.glob(KEEP_FILE_PREFIX + "*.json"):
                try:
                    m = json.loads(p.read_text(encoding="utf-8"))
                    if KeepWindow(_parse(m["from"]), _parse(m["to"])).covers(start, end):
                        p.unlink()
                        removed += 1
                except (ValueError, KeyError, json.JSONDecodeError, OSError):
                    continue
        return removed

    def is_kept(self, e: VaultEntry) -> bool:
        if e.name in self.kept_files():
            return True
        end = e.start + timedelta(seconds=e.duration or 0)
        return any(w.covers(e.start, max(end, e.start + timedelta(seconds=1))) for w in self.keep_windows())

    # -- files --
    def entries(self) -> list[VaultEntry]:
        out = []
        index = self._index()
        for p in sorted(self.root.rglob("*")):
            if not p.is_file() or p.name.startswith((PLACE_PREFIX, "context-")):
                continue
            plain_start = parse_nas_name(p.parent.name, p.name) if p.suffix in AUDIO_EXTENSIONS else None
            if plain_start:
                # A plain recording from the iPhone: known by the watch-style name from its
                # exact start, so everything after (transcripts, "daybook keep") sees one name.
                utc = plain_start.astimezone(timezone.utc)
                out.append(VaultEntry(p, f"daybook-{utc:%Y%m%dT%H%M%S}Z-0000{p.suffix}", utc, None))
                continue
            if p.suffix not in (SUFFIX, SEALED_SUFFIX):
                continue
            name = p.name[: -len(p.suffix)]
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
                (folder / e.name).write_bytes(self.decrypt(e))
            yield folder

    def day_entries(self, day: str) -> list[VaultEntry]:
        return [e for e in self.entries() if e.path.parent.name == day]

    # -- places --
    def _place_files(self) -> list[Path]:
        root = self.root / PLACES_DIR
        if not root.is_dir():
            return []
        return sorted(p for p in root.rglob(PLACE_PREFIX + "*") if p.is_file() and PLACE_NAME.match(p.name))

    def places(self, day: str) -> list[dict]:
        """The visits the iPhone logged for ``day`` (its places/<day>/ folder), oldest first.

        Each is a dict with ``arrived`` and ``left`` (ISO times, ``left`` may be missing for
        a visit still going), ``name``, ``address``, ``lat``, ``lon``. Unreadable files are
        skipped rather than failing the day.
        """
        out = []
        for p in self._place_files():
            if p.parent.name != day:
                continue
            try:
                if p.suffix == SEALED_SUFFIX:
                    visit = json.loads(open_sealed(self.private_key, p.name[: -len(SEALED_SUFFIX)], p.read_bytes()))
                else:
                    visit = json.loads(p.read_text(encoding="utf-8"))
                _parse(visit["arrived"])
            except Exception:  # noqa: BLE001 - a bad file shouldn't sink the day
                log.warning("skipping unreadable place file %s", p.name)
                continue
            out.append({k: visit.get(k) for k in ("arrived", "left", "name", "address", "lat", "lon")})
        return sorted(out, key=lambda v: v["arrived"])

    def context(self, day: str) -> dict:
        """Calendar events, workouts and photo times the iPhone saved for ``day`` ({} if none)."""
        plain = self.root / CONTEXT_DIR / f"context-{day}.json"
        p = plain if plain.is_file() else self.root / CONTEXT_DIR / f"context-{day}.json{SEALED_SUFFIX}"
        if not p.is_file():
            return {}
        try:
            if p == plain:
                data = json.loads(p.read_text(encoding="utf-8"))
            else:
                data = json.loads(open_sealed(self.private_key, p.name[: -len(SEALED_SUFFIX)], p.read_bytes()))
        except Exception:  # noqa: BLE001
            log.warning("skipping unreadable context file %s", p.name)
            return {}
        return {k: data.get(k) or [] for k in ("calendar", "workouts", "photos")}

    def expired_places(self, now: datetime | None = None) -> list[Path]:
        """Place files logged more than ``keep_days`` ago (by the time in their name)."""
        if self.keep_days <= 0:
            return []
        cutoff = (now or datetime.now(timezone.utc)) - timedelta(days=self.keep_days)
        out = []
        for p in self._place_files():
            m = PLACE_NAME.match(p.name)
            if m and datetime.strptime(m.group(1), "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc) <= cutoff:
                out.append(p)
        ctx = self.root / CONTEXT_DIR
        for p in sorted(ctx.glob("context-*")) if ctx.is_dir() else []:
            m = CONTEXT_NAME.match(p.name)
            if m and datetime.strptime(m.group(1), "%Y-%m-%d").replace(tzinfo=timezone.utc) + timedelta(days=1) <= cutoff:
                out.append(p)
        return out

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
