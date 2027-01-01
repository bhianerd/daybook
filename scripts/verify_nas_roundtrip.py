#!/usr/bin/env python3
"""After the iPhone UI test: opens what the app put on the stand-in NAS, the way the PC will.

Reads the pairing file with the one-time code the test saved, then opens every sealed
recording with the key from it and checks each is a real audio file. Mirrors
pipeline/daybook/vault.py (open_key_transfer, open_sealed). Usage: verify_nas_roundtrip.py FOLDER
"""
import base64
import hashlib
import json
import sys
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

root = Path(sys.argv[1])
code = (root / "test-pairing-code.txt").read_text().strip().upper().replace("-", "").replace(" ", "")
f = json.loads((root / "daybook-key-transfer.dbkx").read_text())
assert f["v"] == 1 and f["kdf"] == "pbkdf2-sha256"
k = hashlib.pbkdf2_hmac("sha256", code.encode(), base64.b64decode(f["salt"]), f["iter"], 32)
private = AESGCM(k).decrypt(base64.b64decode(f["nonce"]), base64.b64decode(f["ct"]), b"daybook-key-transfer-v1")
assert len(private) == 32
priv = X25519PrivateKey.from_private_bytes(private)
pub = priv.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
fp = hashlib.sha256(pub).hexdigest().upper()[:12]
assert "-".join(fp[i:i + 4] for i in range(0, 12, 4)) == f["fp"], "key code doesn't match"

sealed = sorted(p for p in root.rglob("daybook-*.m4a.dbk2"))
assert sealed, "no recordings on the stand-in NAS"
for p in sealed:
    blob = p.read_bytes()
    assert blob[:4] == b"DBK2"
    eph, nonce, rest = blob[4:36], blob[36:48], blob[48:]
    name = p.name[: -len(".dbk2")]
    shared = priv.exchange(X25519PublicKey.from_public_bytes(eph))
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=eph + pub,
               info=b"daybook-audio-v1|" + name.encode()).derive(shared)
    audio = AESGCM(key).decrypt(nonce, rest, name.encode())
    assert audio[4:8] == b"ftyp", f"{name} isn't an m4a file"
    print(f"opened {p.relative_to(root)}: {len(audio)} bytes of audio")
print(f"OK: {len(sealed)} recording(s) opened with the key from the pairing file")
