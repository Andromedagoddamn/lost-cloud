"""Regression coverage for optional service helpers without starting their loops."""

import os
import runpy
import time
from pathlib import Path

from maintenance import project_root, write_snapshot

ROOT = Path(__file__).resolve().parents[2]


def test_snapshot_publish_and_project_root_override(tmp_path, monkeypatch):
    monkeypatch.setenv("LOSTCLOUD_ROOT", str(tmp_path))
    assert project_root() == tmp_path
    snapshot = tmp_path / "snapshot.json"
    write_snapshot(snapshot, {"id": "1"})
    write_snapshot(snapshot, {"id": None})
    assert snapshot.read_text(encoding="utf-8") == '{"id": null}'
    assert not list(tmp_path.glob("*.tmp"))


def test_download_snapshot_selects_recent_numeric_partial_files(tmp_path):
    script = runpy.run_path(str(ROOT / "watch-download.py"))
    now = time.time()
    for name, age in [("1.mp3.part", 30), ("2.mp3.part", 10), ("3.mp3.part", 120), ("bad.part", 1)]:
        path = tmp_path / name
        path.write_bytes(b"partial")
        os.utime(path, (now - age, now - age))
    assert script["current_download"](tmp_path, now) == "2"
    assert script["current_download"](tmp_path, now + 61) is None


def test_maintenance_scripts_can_be_loaded_without_starting_services():
    for name in ("apply-staged-update.py", "likes-order.py", "watch-download.py"):
        assert callable(runpy.run_path(str(ROOT / name))["main"])
