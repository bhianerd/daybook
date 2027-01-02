#!/usr/bin/env python3
"""Daybook's 30-day delete, run on the Synology NAS itself (DSM Task Scheduler, daily).

Standard library only, and it needs no key: it decides from file names and keep marks,
never from the audio. Deletes recordings made more than 30 days ago unless a keep mark
covers them: the plain files the iPhone uploads (2027-01-01/14-05-32_UTC-0600.m4a) and
the older locked ones (*.dbk, *.dbk2). Day context and places go after the same 30 days.
Keep marks:

    keep.json          windows and files kept from the PC (`daybook keep`)
    keeps/keep-*.json  "Keep this conversation" marks the iPhone uploaded

Usage:  python3 prune_nas.py /volume1/daybook [--days 30] [--dry-run]
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

NAME = re.compile(r"^daybook-(\d{8}T\d{6})Z-\d+\.[A-Za-z0-9]+\.dbk2?$")
PLAIN = re.compile(r"^(\d{2})-(\d{2})-(\d{2})_UTC([+-])(\d{2})(\d{2})(?:_\d+)?\.m4a$")
DAY = re.compile(r"^(\d{4})-(\d{2})-(\d{2})$")
# Places the iPhone logged: deleted after the same number of days; keep marks don't apply.
CONTEXT = re.compile(r"^context-(\d{4}-\d{2}-\d{2})\.json(\.dbk2)?$")
PLACE = re.compile(r"^place-(\d{8}T\d{6})Z\.json(\.dbk2)?$")


def plain_start(p: Path) -> datetime | None:
    """The exact start of a plain recording from its day folder and name."""
    m, d = PLAIN.match(p.name), DAY.match(p.parent.name)
    if not m or not d:
        return None
    h, mi, s, sign, oh, om = m.groups()
    tz = timezone(timedelta(hours=int(oh), minutes=int(om)) * (-1 if sign == "-" else 1))
    return datetime(int(d[1]), int(d[2]), int(d[3]), int(h), int(mi), int(s), tzinfo=tz).astimezone(timezone.utc)


def parse_time(s: str) -> datetime:
    dt = datetime.fromisoformat(s.replace("Z", "+00:00"))
    return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)


def keep_marks(root: Path) -> tuple[list[tuple[datetime, datetime]], set[str]]:
    windows, files = [], set()
    kj = root / "keep.json"
    if kj.exists():
        data = json.loads(kj.read_text(encoding="utf-8"))
        windows += [(parse_time(w["start"]), parse_time(w["end"])) for w in data.get("windows", [])]
        files |= set(data.get("files", []))
    for p in sorted((root / "keeps").glob("keep-*.json")) if (root / "keeps").is_dir() else []:
        try:
            m = json.loads(p.read_text(encoding="utf-8"))
            windows.append((parse_time(m["from"]), parse_time(m["to"])))
        except (ValueError, KeyError, json.JSONDecodeError, OSError):
            print(f"skipping unreadable keep mark {p.name}", file=sys.stderr)
    return windows, files


def expired(root: Path, days: int, now: datetime) -> list[Path]:
    windows, kept_files = keep_marks(root)
    cutoff = now - timedelta(days=days)
    out = []
    for p in sorted(root.rglob("*")):
        ctx = CONTEXT.match(p.name)
        if p.is_file() and ctx:
            if datetime.strptime(ctx.group(1), "%Y-%m-%d").replace(tzinfo=timezone.utc) + timedelta(days=1) <= cutoff:
                out.append(p)
            continue
        place = PLACE.match(p.name)
        if p.is_file() and place:
            if datetime.strptime(place.group(1), "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc) <= cutoff:
                out.append(p)
            continue
        if not p.is_file():
            continue
        m = NAME.match(p.name)
        if m:
            start = datetime.strptime(m.group(1), "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc)
            original = p.name.rsplit(".", 1)[0]
        else:
            start = plain_start(p)
            if start is None:
                continue
            # The vault knows a plain recording by the watch-style name from its start.
            original = f"daybook-{start:%Y%m%dT%H%M%S}Z-0000.m4a"
        covered = any(start < e and start + timedelta(minutes=2) > s for s, e in windows)
        if start <= cutoff and original not in kept_files and not covered:
            out.append(p)
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("root", type=Path)
    ap.add_argument("--days", type=int, default=30)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)
    if args.days <= 0 or not args.root.is_dir():
        print("nothing to do", file=sys.stderr)
        return 0
    old = expired(args.root, args.days, datetime.now(timezone.utc))
    for p in old:
        if not args.dry_run:
            p.unlink()
    print(("Would delete" if args.dry_run else "Deleted") + f" {len(old)} recording(s) older than {args.days} days.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
