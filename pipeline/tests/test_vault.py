"""The encrypted raw-audio vault: round trip, 30-day expiry, keep marks, watch keep files."""

import os
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

from daybook.actions import Daybook
from daybook.cli import main
from daybook.config import Config
from daybook.vault import SUFFIX, Vault, decrypt_bytes, import_folder

NOW = datetime(2027, 2, 15, 12, 0, tzinfo=timezone.utc)


def _fake_audio(folder, when: datetime, idx: int, payload: bytes = b"synthetic audio bytes") -> str:
    name = f"daybook-{when:%Y%m%dT%H%M%S}Z-{idx:04d}.m4a"
    (folder / name).write_bytes(payload + bytes([idx % 256]) * 64)
    return name


def test_import_encrypts_and_removes_plain_copy(tmp_path):
    inbox = tmp_path / "inbox"
    inbox.mkdir()
    name = _fake_audio(inbox, NOW - timedelta(days=1), 1)
    original = (inbox / name).read_bytes()
    vault = Vault(tmp_path / "home")
    r = import_folder(vault, inbox)
    assert r["imported"] == [name]
    assert not (inbox / name).exists()
    entry = vault.find(name)
    blob = entry.path.read_bytes()
    assert original not in blob and entry.path.name.endswith(SUFFIX)
    assert decrypt_bytes(vault.key, name, blob) == original
    with vault.opened([entry]) as folder:
        assert (folder / name).read_bytes() == original
    assert not any((tmp_path / "home" / "tmp").iterdir())  # decrypted copy is gone


def test_renamed_file_does_not_decrypt(tmp_path):
    vault = Vault(tmp_path / "home")
    blob = vault.add(_write(tmp_path, "daybook-20270101T000000Z-0001.m4a")).read_bytes()
    with pytest.raises(Exception):
        decrypt_bytes(vault.key, "daybook-20270101T000000Z-0002.m4a", blob)


def _write(tmp_path, name):
    p = tmp_path / name
    p.write_bytes(b"x" * 100)
    return p


def test_expiry_respects_keep_windows_and_files(tmp_path):
    inbox = tmp_path / "inbox"
    inbox.mkdir()
    old_a = _fake_audio(inbox, NOW - timedelta(days=40), 1)
    old_b = _fake_audio(inbox, NOW - timedelta(days=35, hours=2), 2)
    old_c = _fake_audio(inbox, NOW - timedelta(days=31), 3)
    recent = _fake_audio(inbox, NOW - timedelta(days=2), 4)
    vault = Vault(tmp_path / "home", keep_days=30)
    import_folder(vault, inbox)
    b_start = NOW - timedelta(days=35, hours=2)
    vault.add_keep_window(b_start - timedelta(minutes=15), b_start + timedelta(minutes=15), note="dinner")
    vault.keep_file(old_c)
    assert [e.name for e in vault.expired(NOW)] == [old_a]
    cfg = Config(home=tmp_path / "home")
    report = Daybook(cfg).prune(now=NOW)
    assert report["kept"] == 2
    left = {e.name for e in vault.entries()}
    assert left == {old_b, old_c, recent}


def test_watch_keep_file_becomes_keep_window(tmp_path):
    inbox = tmp_path / "inbox"
    inbox.mkdir()
    t = NOW - timedelta(days=45)
    name = _fake_audio(inbox, t, 7)
    (inbox / "keep-20261231T020000Z.json").write_text(json.dumps(
        {"from": (t - timedelta(minutes=15)).isoformat(), "to": (t + timedelta(minutes=15)).isoformat()}))
    vault = Vault(tmp_path / "home")
    r = import_folder(vault, inbox)
    assert r["keep_marks"] == 1 and not any(inbox.iterdir())
    assert vault.keep_windows()[0].source == "watch"
    assert vault.expired(NOW) == []
    assert vault.is_kept(vault.find(name))


def test_unkeep_lets_it_expire_again(tmp_path):
    vault = Vault(tmp_path / "home")
    start = NOW - timedelta(days=50)
    vault.add_keep_window(start, start + timedelta(hours=1))
    assert vault.unkeep(start, start + timedelta(minutes=5)) == 1
    assert vault.keep_windows() == []


def test_cli_keep_and_vault_listing(tmp_path, capsys):
    home = tmp_path / "home"
    assert main(["--home", str(home), "keep", "--day", "2026-12-30", "--note", "birthday"]) == 0
    assert main(["--home", str(home), "vault"]) == 0
    out = capsys.readouterr().out
    assert "kept forever" in out and "birthday" in out


def test_sealed_upload_from_iphone_opens_only_with_this_pc(tmp_path):
    from daybook.vault import PUBLIC_KEY_FILE, Vault, open_sealed, seal_bytes, public_key_bytes
    import base64

    nas = tmp_path / "nas"
    vault = Vault(tmp_path / "home", root=nas)
    path, fp = vault.publish_public_key()
    kind, b64, shown = (nas / PUBLIC_KEY_FILE).read_text().split()
    assert kind == "daybook-x25519" and shown == fp
    pub = base64.b64decode(b64)
    # What the phone uploads into a day folder.
    name = "daybook-20270101T120000Z-0003.m4a"
    day = nas / "2027-01-01"
    day.mkdir()
    (day / (name + ".dbk2")).write_bytes(seal_bytes(pub, name, b"phone audio"))
    entry = vault.find(name)
    assert entry is not None and vault.decrypt(entry) == b"phone audio"
    with vault.opened([entry]) as folder:
        assert (folder / name).read_bytes() == b"phone audio"
    other = Vault(tmp_path / "other-home", root=tmp_path / "x")
    with pytest.raises(Exception):
        open_sealed(other.private_key, name, (day / (name + ".dbk2")).read_bytes())
    assert public_key_bytes(vault.private_key) == pub


def test_nas_prune_script_matches_vault_rules(tmp_path):
    import importlib.util
    import pathlib

    spec = importlib.util.spec_from_file_location(
        "prune_nas", pathlib.Path(__file__).resolve().parents[2] / "nas" / "prune_nas.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    root = tmp_path / "nas"
    (root / "2026-12-01").mkdir(parents=True)
    (root / "keeps").mkdir()
    old = NOW - timedelta(days=40)
    kept_t = NOW - timedelta(days=45)
    names = {
        "old": f"daybook-{old:%Y%m%dT%H%M%S}Z-0001.m4a.dbk2",
        "kept": f"daybook-{kept_t:%Y%m%dT%H%M%S}Z-0002.m4a.dbk2",
        "new": f"daybook-{NOW - timedelta(days=3):%Y%m%dT%H%M%S}Z-0003.m4a.dbk2",
    }
    for n in names.values():
        (root / "2026-12-01" / n).write_bytes(b"ciphertext")
    (root / "keeps" / "keep-20261231T000000Z.json").write_text(json.dumps(
        {"from": (kept_t - timedelta(minutes=15)).isoformat(), "to": (kept_t + timedelta(minutes=15)).isoformat()}))
    gone = mod.expired(root, 30, NOW)
    assert [p.name for p in gone] == [names["old"]]


def _sealed_place(vault, nas, arrived: datetime, left: datetime | None, name: str = "Test Cafe"):
    from daybook.vault import public_key_bytes, seal_bytes

    pub = public_key_bytes(vault.private_key)
    fname = f"place-{arrived:%Y%m%dT%H%M%S}Z.json"
    day = nas / "places" / f"{arrived:%Y-%m-%d}"
    day.mkdir(parents=True, exist_ok=True)
    visit = {"arrived": arrived.isoformat(), "left": left.isoformat() if left else None,
             "name": name, "address": "1 Example St", "lat": 0.0, "lon": 0.0}
    (day / (fname + ".dbk2")).write_bytes(seal_bytes(pub, fname, json.dumps(visit).encode()))
    return day / (fname + ".dbk2")


def test_places_open_by_day_and_stay_out_of_audio(tmp_path):
    nas = tmp_path / "nas"
    vault = Vault(tmp_path / "home", root=nas)
    t = datetime(2027, 1, 1, 15, 0, tzinfo=timezone.utc)
    _sealed_place(vault, nas, t + timedelta(hours=3), None, "Later Park")
    _sealed_place(vault, nas, t, t + timedelta(hours=1))
    (nas / "places" / "2027-01-01" / "place-20270101T170000Z.json.dbk2").write_bytes(b"DBK2 not really")
    visits = vault.places("2027-01-01")
    assert [v["name"] for v in visits] == ["Test Cafe", "Later Park"]
    assert visits[1]["left"] is None
    assert vault.entries() == []  # never mistaken for recordings
    assert vault.places("2027-01-02") == []


def test_places_expire_with_audio_and_on_the_nas(tmp_path):
    import importlib.util
    from pathlib import Path

    nas = tmp_path / "nas"
    vault = Vault(tmp_path / "home", root=nas, keep_days=30)
    old = _sealed_place(vault, nas, NOW - timedelta(days=31), NOW - timedelta(days=31) + timedelta(hours=1))
    new = _sealed_place(vault, nas, NOW - timedelta(days=2), None)
    assert vault.expired_places(NOW) == [old]
    spec = importlib.util.spec_from_file_location(
        "prune_nas", Path(__file__).resolve().parents[2] / "nas" / "prune_nas.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    assert mod.expired(nas, 30, NOW) == [old]
    assert new.exists()


def test_places_section_in_transcript_markdown():
    from daybook.transcript import render_markdown

    data = {"day": "2027-01-01", "timezone": "America/Chicago", "generated_at": "x",
            "models": {"asr": "a", "diarizer": "d"}, "speakers": {}, "segments": [], "files": [],
            "places": [{"local_from": "09:00", "local_to": "10:00", "name": "Test Cafe", "address": "1 Example St"},
                       {"local_from": "12:00", "local_to": None, "name": None, "address": None}]}
    md = render_markdown(data)
    assert "## Places" in md
    assert "- 09:00–10:00 · Test Cafe, 1 Example St" in md
    assert "- 12:00, still there · Unnamed place" in md


def test_day_context_opens_renders_and_expires(tmp_path):
    import importlib.util
    from pathlib import Path

    from daybook.cli import attach_context
    from daybook.transcript import save
    from daybook.vault import public_key_bytes, seal_bytes

    nas = tmp_path / "nas"
    vault = Vault(tmp_path / "home", root=nas, keep_days=30)
    pub = public_key_bytes(vault.private_key)
    (nas / "context").mkdir()
    ctx = {"day": "2027-01-01", "calendar": [{"title": "Team sync", "start": "2027-01-01T15:00:00Z",
                                              "end": "2027-01-01T15:30:00Z", "all_day": False}],
           "workouts": [{"type": "Tennis", "start": "2027-01-01T18:00:00Z", "end": "2027-01-01T19:00:00Z", "minutes": 60}],
           "photos": ["2027-01-01T20:00:00Z", "2027-01-01T20:05:00Z", "2027-01-01T23:00:00Z"]}
    name = "context-2027-01-01.json"
    (nas / "context" / (name + ".dbk2")).write_bytes(seal_bytes(pub, name, json.dumps(ctx).encode()))
    got = vault.context("2027-01-01")
    assert got["workouts"][0]["type"] == "Tennis" and vault.context("2027-01-02") == {}
    assert vault.entries() == []

    t = tmp_path / "t.json"
    save(t, {"schema": "daybook.transcript/1", "day": "2027-01-01", "timezone": "UTC", "generated_at": "x",
             "models": {"asr": "a", "diarizer": "d"}, "speakers": {}, "segments": [], "files": []})
    attach_context(t, got, "UTC")
    md = t.with_suffix(".md").read_text()
    assert "- Calendar 15:00–15:30 · Team sync" in md
    assert "- Workout 18:00 · Tennis, 60 min" in md
    assert "- 3 photo(s): 20:00–20:05 (2), 23:00" in md

    later = datetime(2027, 2, 15, tzinfo=timezone.utc)
    assert vault.expired_places(later) == [nas / "context" / (name + ".dbk2")]
    spec = importlib.util.spec_from_file_location(
        "prune_nas", Path(__file__).resolve().parents[2] / "nas" / "prune_nas.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    assert mod.expired(nas, 30, later) == [nas / "context" / (name + ".dbk2")]


def test_pairing_with_the_iphone_key(tmp_path):
    from daybook.vault import (KEY_TRANSFER_FILE, Vault, fingerprint, make_key_transfer, open_key_transfer,
                               open_sealed, public_key_bytes, seal_bytes)

    iphone_key = os.urandom(32)
    code = "AB12-CD34-EF56-GH78-JK9M"
    blob = make_key_transfer(iphone_key, code, iterations=1000)
    assert b"PLAIN" not in blob and iphone_key.hex().encode() not in blob
    # Lower case, spaces and O for 0 still work; a wrong code doesn't.
    assert open_key_transfer(blob, "ab12 cd34 ef56 gh78 jk9m") == iphone_key
    with pytest.raises(ValueError):
        open_key_transfer(blob, "AB12-CD34-EF56-GH78-JK9N")

    vault = Vault(tmp_path / "home", root=tmp_path / "nas")
    old = vault.private_key  # an older setup's PC key is kept aside, not lost
    (vault.root / KEY_TRANSFER_FILE).write_bytes(blob)
    fp = vault.pair(code)
    assert fp == fingerprint(public_key_bytes(iphone_key))
    assert not (vault.root / KEY_TRANSFER_FILE).exists()
    assert list((tmp_path / "home" / "keys").glob("nas-x25519.key.replaced-*"))
    # A fresh vault object reads the paired key back and opens what the iPhone sealed.
    again = Vault(tmp_path / "home", root=tmp_path / "nas")
    sealed = seal_bytes(public_key_bytes(iphone_key), "daybook-20270101T100000Z-0001.m4a", b"audio")
    assert open_sealed(again.private_key, "daybook-20270101T100000Z-0001.m4a", sealed) == b"audio"
    assert again.private_key != old


def _plain_recording(nas, start: datetime, payload: bytes = b"\x00\x00\x00\x18ftypM4A plain audio") -> Path:
    """What iPhone build 16 uploads: a plain file named by local time and UTC offset."""
    local = start.astimezone(timezone(timedelta(hours=-6)))
    day = nas / f"{local:%Y-%m-%d}"
    day.mkdir(parents=True, exist_ok=True)
    p = day / f"{local:%H-%M-%S}_UTC-0600.m4a"
    p.write_bytes(payload)
    return p


def test_plain_recordings_from_the_iphone_need_no_key(tmp_path):
    from daybook.ingest import parse_nas_name

    nas = tmp_path / "nas"
    home = tmp_path / "home"
    vault = Vault(home, root=nas)
    t = datetime(2027, 1, 1, 20, 5, 32, tzinfo=timezone.utc)  # 2:05:32 PM at UTC-6
    p = _plain_recording(nas, t)
    assert p.relative_to(nas).as_posix() == "2027-01-01/14-05-32_UTC-0600.m4a"
    assert parse_nas_name("2027-01-01", p.name) == t
    (entry,) = vault.entries()
    assert entry.start == t and entry.name == "daybook-20270101T200532Z-0000.m4a"
    assert vault.day_entries("2027-01-01") == [entry]
    assert vault.decrypt(entry) == p.read_bytes()
    with vault.opened([entry]) as folder:
        assert (folder / entry.name).read_bytes() == p.read_bytes()
    assert not (home / "keys").exists(), "reading plain files must not make or need a key"


def test_plain_files_expire_after_30_days_unless_kept(tmp_path):
    import importlib.util
    import pathlib

    nas = tmp_path / "nas"
    vault = Vault(tmp_path / "home", root=nas, keep_days=30)
    old = _plain_recording(nas, NOW - timedelta(days=40))
    kept_t = NOW - timedelta(days=45)
    kept = _plain_recording(nas, kept_t)
    new = _plain_recording(nas, NOW - timedelta(days=3))
    (nas / "keeps").mkdir()
    (nas / "keeps" / "keep-20261231T000000Z.json").write_text(json.dumps(
        {"from": (kept_t - timedelta(minutes=15)).isoformat(), "to": (kept_t + timedelta(minutes=15)).isoformat()}))
    ctx_old = nas / "context" / f"context-{NOW - timedelta(days=40):%Y-%m-%d}.json"
    ctx_old.parent.mkdir()
    ctx_old.write_text('{"calendar": [], "workouts": [], "photos": []}')
    assert [e.path for e in vault.expired(NOW)] == [old]
    assert vault.expired_places(NOW) == [ctx_old]
    spec = importlib.util.spec_from_file_location(
        "prune_nas", pathlib.Path(__file__).resolve().parents[2] / "nas" / "prune_nas.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    assert sorted(mod.expired(nas, 30, NOW)) == sorted([old, ctx_old])
    assert kept.exists() and new.exists()


def test_plain_places_and_context_read_without_a_key(tmp_path):
    nas = tmp_path / "nas"
    home = tmp_path / "home"
    vault = Vault(home, root=nas)
    arrived = datetime(2027, 1, 1, 15, 0, tzinfo=timezone.utc)
    day = nas / "places" / "2027-01-01"
    day.mkdir(parents=True)
    (day / f"place-{arrived:%Y%m%dT%H%M%S}Z.json").write_text(json.dumps(
        {"arrived": arrived.isoformat(), "left": None, "name": "Test Cafe", "address": "1 Example St", "lat": 0, "lon": 0}))
    (nas / "context").mkdir()
    (nas / "context" / "context-2027-01-01.json").write_text(json.dumps(
        {"calendar": [{"title": "Lunch"}], "workouts": [], "photos": []}))
    assert [v["name"] for v in vault.places("2027-01-01")] == ["Test Cafe"]
    assert vault.context("2027-01-01")["calendar"] == [{"title": "Lunch"}]
    assert vault.entries() == []
    assert not (home / "keys").exists()
