import json

import numpy as np

from daybook.actions import Daybook
from daybook.cli import main
from test_whos_this import fake_transcript, queue, vec


def test_cli_whos_this_people_prune(cfg, capsys):
    db = Daybook(cfg)
    fake_transcript(db, "2026-12-30", ["S1", "S2"])
    a = queue(db, "2026-12-30", "S1", vec(1))
    b = queue(db, "2026-12-30", "S2", vec(2))
    home = ["--home", str(cfg.home)]

    assert main(home + ["whos-this", "list", "--json"]) == 0
    assert {i["id"] for i in json.loads(capsys.readouterr().out)} == {a, b}
    assert main(home + ["whos-this", "name", a, "Alex"]) == 0
    assert main(home + ["whos-this", "never-keep", b, "--forget-voice"]) == 0
    capsys.readouterr()
    assert main(home + ["whos-this", "list"]) == 0
    assert "Nobody waiting" in capsys.readouterr().out
    assert main(home + ["people", "list"]) == 0
    assert "Alex" in capsys.readouterr().out
    assert main(home + ["people", "forget", "Alex", "--drop-text"]) == 0
    data = json.loads(db.store.transcript_path("2026-12-30").read_text())
    assert data["segments"] == [] and data["speakers"] == {}
    assert main(home + ["people", "forget", "Alex"]) == 1
    assert main(home + ["prune", "--dry-run"]) == 0
    assert "Would delete 0" in capsys.readouterr().out
