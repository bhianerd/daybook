#!/usr/bin/env python3
"""After the iPhone UI tests: checks what the app left on the stand-in NAS, as the PC will see it.

Every recording must be a plain m4a in a day folder with a readable name
(yyyy-MM-dd/HH-mm-ss_UTC+hhmm.m4a), day context and places plain JSON, and nothing locked
left except the one test file that was locked to another key (it must never be removed).
Usage: verify_nas_roundtrip.py FOLDER
"""
import json
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
NAME = re.compile(r"^\d{4}-\d{2}-\d{2}/\d{2}-\d{2}-\d{2}_UTC[+-]\d{4}(_\d+)?\.m4a$")
STRAY = "2027-01-14/daybook-20270114T120000Z-0099.m4a.dbk2"
files = sorted(str(p.relative_to(root)).replace("\\", "/") for p in root.rglob("*") if p.is_file())
files = [f for f in files if not f.startswith("test-")]
recordings = [f for f in files if NAME.match(f)]
assert recordings, f"no plain recordings on the stand-in NAS: {files}"
for f in recordings:
    audio = (root / f).read_bytes()
    assert audio[4:8] == b"ftyp", f"{f} isn't an m4a file"
    print(f"plain recording {f}: {len(audio)} bytes")
for f in files:
    if f.endswith(".json"):
        json.loads((root / f).read_text())
        print(f"plain {f}")
locked = [f for f in files if f.endswith(".dbk2")]
assert locked == [STRAY], f"locked files left: {locked}"
assert not any(f.endswith(".dbkx") for f in files), "a pairing file is still there"
others = [f for f in files if f not in recordings and not f.endswith((".json", ".dbk2"))]
assert not others, f"unexpected files: {others}"
print(f"OK: {len(recordings)} plain recording(s); the file that can't be opened was left alone")
