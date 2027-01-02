"""Command line: python -m daybook <command> ..."""

from __future__ import annotations

import argparse
import json
import logging
import subprocess
import sys
from datetime import datetime
from pathlib import Path

from .config import load_config


def _parse_start(value: str) -> datetime:
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is None:
        dt = dt.astimezone()  # naive -> this computer's local zone
    return dt


def attach_places(transcript_json: Path, places: list[dict], timezone_name: str | None) -> None:
    """Adds the day's places to transcript.json and rewrites transcript.md with them."""
    if not places:
        return
    from .process import local_tz
    from .transcript import load, save

    tz = local_tz(timezone_name)
    fmt = lambda iso: datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(tz).strftime("%H:%M")  # noqa: E731
    data = load(transcript_json)
    data["places"] = [dict(v, local_from=fmt(v["arrived"]), local_to=fmt(v["left"]) if v.get("left") else None)
                      for v in places]
    save(transcript_json, data)  # also rewrites transcript.md


def attach_context(transcript_json: Path, ctx: dict, timezone_name: str | None) -> None:
    """Adds calendar events, workouts and photo times to the transcript files."""
    if not any(ctx.values()):
        return
    from .process import local_tz
    from .transcript import load, save

    tz = local_tz(timezone_name)
    hm = lambda iso: datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(tz).strftime("%H:%M")  # noqa: E731
    data = load(transcript_json)
    data["calendar"] = [dict(e, local_from=hm(e["start"]), local_to=hm(e["end"])) for e in ctx.get("calendar", [])]
    data["workouts"] = [dict(w, local_from=hm(w["start"])) for w in ctx.get("workouts", [])]
    data["photo_times"] = [hm(t) for t in ctx.get("photos", [])]
    save(transcript_json, data)


def polish_transcript(transcript_json: Path, mode: str) -> dict:
    """Tags Telugu segments and (mode "codex") has Codex translate them; rewrites the files."""
    from .polish import polish
    from .transcript import load, save

    data = load(transcript_json)
    summary = polish(data, mode)
    save(transcript_json, data)
    return summary


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="daybook", description="Daybook local audio pipeline")
    p.add_argument("--home", type=Path, help="data root (default: $DAYBOOK_HOME or ~/Daybook)")
    p.add_argument("-v", "--verbose", action="store_true")
    sub = p.add_subparsers(dest="cmd", required=True)

    im = sub.add_parser("import", help="encrypt a folder of recordings into the vault (and delete the plain copies)")
    im.add_argument("folder", type=Path)
    im.add_argument("--keep-source", action="store_true", help="leave the plain files where they are")

    kp = sub.add_parser("keep", help="keep recordings past the 30-day delete")
    kp.add_argument("--from", dest="start", type=_parse_start, help="start of the time to keep (ISO 8601)")
    kp.add_argument("--to", dest="end", type=_parse_start, help="end of the time to keep (ISO 8601)")
    kp.add_argument("--day", help="keep a whole day, YYYY-MM-DD")
    kp.add_argument("--file", help="keep one recording by file name")
    kp.add_argument("--note", default="")
    uk = sub.add_parser("unkeep", help="let kept recordings in a time range expire again")
    uk.add_argument("--from", dest="start", type=_parse_start, required=True)
    uk.add_argument("--to", dest="end", type=_parse_start, required=True)
    sub.add_parser("vault", help="what's in the encrypted vault, and what's kept")
    pa = sub.add_parser("pair", help="take the iPhone's recording key, with the code from Pair your PC in the iPhone app")
    pa.add_argument("code", help="the one-time pairing code the iPhone shows")
    sub.add_parser("keys", help="(older setups) make a PC key and put its public half in the vault; the iPhone now makes the key itself, so use pair")

    pr = sub.add_parser("process", help="transcribe and label one day's audio")
    pr.add_argument("folder", type=Path, nargs="?", help="a folder of plain audio (omit with --vault-day)")
    pr.add_argument("--vault-day", help="process this day (YYYY-MM-DD) from the encrypted vault")
    pr.add_argument("--start", type=_parse_start,
                    help="start time of the first file (ISO 8601); files are then laid end to end")
    pr.add_argument("--day", help="day label YYYY-MM-DD (default: local date of the first file)")
    pr.add_argument("--diarizer", choices=["auto", "pyannote", "cluster"])
    pr.add_argument("--embedder", choices=["ecapa", "mfcc"])
    pr.add_argument("--asr-model", help="faster-whisper model, e.g. large-v3-turbo, small, tiny")
    pr.add_argument("--device", choices=["auto", "cuda", "cpu"])
    pr.add_argument("--language", help="force a language code, e.g. en")
    pr.add_argument("--polish", choices=["codex", "off"],
                    help="codex: have the Codex CLI translate Telugu segments (text only)")

    po = sub.add_parser("polish", help="translate a processed day's Telugu segments with Codex")
    po.add_argument("day", help="YYYY-MM-DD")
    po.add_argument("--off", action="store_true", help="only tag languages, send nothing")

    wt = sub.add_parser("whos-this", help="unknown voices waiting for a name")
    wsub = wt.add_subparsers(dest="action", required=True)
    wl = wsub.add_parser("list")
    wl.add_argument("--json", action="store_true")
    wn = wsub.add_parser("name")
    wn.add_argument("id")
    wn.add_argument("person")
    wsub.add_parser("mark-tv").add_argument("id")
    nk = wsub.add_parser("never-keep")
    nk.add_argument("id")
    nk.add_argument("--forget-voice", action="store_true",
                    help="also discard the voice itself (future recordings of it will not be auto-dropped)")
    wsub.add_parser("clip", help="export the sample clips of an item as WAV files").add_argument("id")

    pe = sub.add_parser("people", help="named voices")
    psub = pe.add_subparsers(dest="action", required=True)
    pl = psub.add_parser("list")
    pl.add_argument("--json", action="store_true")
    pf = psub.add_parser("forget", help="delete a person and their voiceprint entirely")
    pf.add_argument("person")
    pf.add_argument("--drop-text", action="store_true", help="also delete their words from transcripts")

    dr = sub.add_parser("doctor", help="check ffmpeg, GPU, models and token")
    dr.add_argument("--full", action="store_true", help="also load whisper tiny and the pyannote model")

    pn = sub.add_parser("prune", help="expire ignored Who's this? items and raw audio older than 30 days (except kept)")
    pn.add_argument("--dry-run", action="store_true")
    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    logging.basicConfig(level=logging.INFO if args.verbose else logging.WARNING, format="%(message)s")
    cfg = load_config(args.home)

    if args.cmd == "doctor":
        from .doctor import run

        return run(cfg, full=args.full)

    if args.cmd == "process":
        from .process import process_day

        for opt, attr in (("diarizer", "diarizer"), ("embedder", "embedder"), ("asr_model", "asr_model"),
                          ("device", "device"), ("language", "language")):
            if getattr(args, opt):
                setattr(cfg, attr, getattr(args, opt))
        if args.vault_day:
            from .vault import Vault

            vault = Vault.from_config(cfg)
            entries = vault.day_entries(args.vault_day)
            if not entries:
                print(f"Nothing in the vault for {args.vault_day}.", file=sys.stderr)
                return 1
            # Decrypted only into a temporary folder that's deleted when processing ends.
            with vault.opened(entries) as folder:
                out = process_day(folder, cfg, start_override=args.start, day=args.day or args.vault_day)
            attach_places(out, vault.places(args.vault_day), cfg.timezone)
            attach_context(out, vault.context(args.vault_day), cfg.timezone)
        elif args.folder:
            out = process_day(args.folder, cfg, start_override=args.start, day=args.day)
        else:
            print("Give a folder or --vault-day.", file=sys.stderr)
            return 2
        p = polish_transcript(out, args.polish or cfg.polish)
        if p["telugu_segments"]:
            print(f"Telugu: {p['telugu_segments']} segment(s), {p['translated']} translated"
                  + (" by Codex" if p["by"] else " (Codex unavailable: run `daybook polish` later)"))
        data = json.loads(out.read_text(encoding="utf-8"))
        unknown = sum(1 for s in data["speakers"].values() if s["status"] == "unknown")
        print(f"Wrote {out} and {out.with_suffix('.md').name}: {len(data['segments'])} segments, "
              f"{len(data['speakers'])} speakers ({unknown} unknown)")
        return 0

    if args.cmd == "polish":
        from .store import Store

        path = Store(cfg.home).transcript_path(args.day)
        if not path.exists():
            print(f"No transcript for {args.day} yet: run `daybook process --vault-day {args.day}`.", file=sys.stderr)
            return 1
        p = polish_transcript(path, "off" if args.off else "codex")
        print(f"Telugu: {p['telugu_segments']} segment(s), {p['translated']} translated"
              + (" by Codex" if p["by"] else ""))
        return 0

    if args.cmd in ("import", "keep", "unkeep", "vault", "keys", "pair"):
        return _vault_command(args, cfg)

    from .actions import Daybook

    db = Daybook(cfg)
    if args.cmd == "whos-this":
        if args.action == "list":
            items = sorted(db.queue.items().values(), key=lambda i: i["added_at"])
            if args.json:
                print(json.dumps(items, indent=2))
            elif not items:
                print("Nobody waiting.")
            for it in items if not args.json else []:
                days = ", ".join(sorted({o["day"] for o in it["occurrences"]}))
                hint = ""
                if it.get("suggestion"):
                    hint = f"  maybe {it['suggestion']['person']}? ({it['suggestion']['confidence']:.2f})"
                print(f"{it['id']}  {it['speech_seconds']:>6.0f}s  {days}{hint}")
                for s in it["samples"][:3]:
                    print(f"          {s['wall_start'][11:19]}  {s['file']} @ {s['start']:.1f}s  \"{s['snippet']}\"")
        elif args.action == "name":
            resolved = db.name(args.id, args.person)
            extra = f" (also matched {', '.join(resolved[1:])})" if len(resolved) > 1 else ""
            print(f"Saved {args.person}'s voice{extra}.")
        elif args.action == "mark-tv":
            secs = db.block(args.id, "tv")
            print(f"Marked as TV; dropped {secs:.0f}s of transcript. Future matches are dropped too.")
        elif args.action == "never-keep":
            secs = db.block(args.id, "never_keep", remember_voice=not args.forget_voice)
            tail = "" if args.forget_voice else " Future matches are dropped automatically."
            print(f"Dropped {secs:.0f}s of transcript and the stored voice sample.{tail}")
        elif args.action == "clip":
            item = db._require(args.id)
            outdir = cfg.home / "whos_this" / "clips"
            outdir.mkdir(parents=True, exist_ok=True)
            from .vault import Vault

            vault = Vault.from_config(cfg)
            for n, s in enumerate(item["samples"], 1):
                out = outdir / f"{args.id}-{n}.wav"
                src = Path(s["path"])
                entry = None if src.exists() else vault.find(src.name)
                if not src.exists() and entry is None:
                    print(f"{src.name} is no longer kept (raw audio is deleted after {cfg.raw_audio_days} days).")
                    continue
                if entry is None:
                    _clip(src, s, out)
                else:
                    with vault.opened([entry]) as folder:
                        _clip(folder / entry.name, s, out)
                print(out)
        return 0

    if args.cmd == "people":
        if args.action == "list":
            people = db.people.people()
            if args.json:
                print(json.dumps(people, indent=2))
            elif not people:
                print("No named voices yet.")
            for rec in sorted(people.values(), key=lambda r: r["name"].casefold()) if not args.json else []:
                clips = sum(rec.get("clips", {}).values())
                print(f"{rec['name']:<24} {clips:>3} clip(s)  last heard {rec.get('last_seen_day', '-')}")
        elif args.action == "forget":
            if not db.forget_person(args.person, drop_text=args.drop_text):
                print(f"No person named {args.person!r}.", file=sys.stderr)
                return 1
            print(f"Deleted {args.person}'s voiceprint" + (" and their words." if args.drop_text
                                                           else "; their lines are now unnamed."))
        return 0

    if args.cmd == "prune":
        report = db.prune(dry_run=args.dry_run)
        verb = "Would delete" if args.dry_run else "Deleted"
        print(f"{verb} {len(report['whos_this_expired'])} Who's this? item(s) and "
              f"{len(report['audio_deleted'])} audio file(s) older than {cfg.raw_audio_days} days"
              f" ({report.get('kept', 0)} kept file(s) left alone).")
        return 0
    return 2


def _clip(src: Path, s: dict, out: Path) -> None:
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-ss", str(s["start"]),
                    "-to", str(s["end"]), "-i", str(src), "-ac", "1", str(out)], check=True)


def _vault_command(args, cfg) -> int:
    from datetime import timedelta

    from .vault import Vault, import_folder

    vault = Vault.from_config(cfg)
    if args.cmd == "pair":
        try:
            fp = vault.pair(args.code)
        except (FileNotFoundError, ValueError) as e:
            print(f"Couldn't pair: {e}")
            return 1
        print(f"Paired. This PC now has the iPhone's recording key. Key code: {fp}")
        print("It should match the key code on the iPhone's NAS screen. The pairing file on the NAS is deleted.")
        return 0
    if args.cmd == "keys":
        path, fp = vault.publish_public_key()
        print(f"This PC's key for iPhone uploads is ready. Its public half is in {path}.")
        print(f"Fingerprint: {fp}  (the iPhone app shows the same code once it has fetched the key)")
        print(f"The private half stays in {cfg.home / 'keys'}; keep that folder out of backups that leave this PC.")
        return 0
    if args.cmd == "import":
        r = import_folder(vault, args.folder, keep_source=args.keep_source)
        tail = "" if args.keep_source else " The plain copies were deleted."
        print(f"Encrypted {len(r['imported'])} recording(s) into the vault and added {r['keep_marks']} keep mark(s)."
              + (f" Skipped {len(r['skipped'])}." if r["skipped"] else "") + tail)
        return 0
    if args.cmd == "keep":
        if args.file:
            vault.keep_file(args.file)
            print(f"Keeping {args.file} past the {cfg.raw_audio_days}-day delete.")
            return 0
        if args.day:
            start = _parse_start(args.day + "T00:00:00")
            end = start + timedelta(days=1)
        elif args.start and args.end:
            start, end = args.start, args.end
        else:
            print("Give --file, --day, or --from and --to.", file=sys.stderr)
            return 2
        vault.add_keep_window(start, end, note=args.note)
        print(f"Keeping recordings from {start:%Y-%m-%d %H:%M} to {end:%Y-%m-%d %H:%M} past the "
              f"{cfg.raw_audio_days}-day delete.")
        return 0
    if args.cmd == "unkeep":
        n = vault.unkeep(args.start, args.end)
        print(f"Removed {n} keep mark(s); those recordings now expire after {cfg.raw_audio_days} days.")
        return 0
    entries = vault.entries()
    kept = [e for e in entries if vault.is_kept(e)]
    days = sorted({e.path.parent.name for e in entries})
    print(f"{len(entries)} recording(s) over {len(days)} day(s); {len(kept)} kept forever; "
          f"{len(vault.expired())} due for deletion at the next prune.")
    for w in vault.keep_windows():
        print(f"  keep {w.start.astimezone():%Y-%m-%d %H:%M} to {w.end.astimezone():%H:%M} ({w.source})"
              + (f" {w.note}" if w.note else ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
