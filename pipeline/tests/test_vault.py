"""The encrypted raw-audio vault: round trip, 30-day expiry, keep marks, watch keep files."""

import json
from datetime import datetime, timedelta, timezone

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
