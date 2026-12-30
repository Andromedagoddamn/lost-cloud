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


def make_watcher(root):
    audio = root / "data/audio"
    audio.mkdir(parents=True)
    dist = root / "frontend/dist"
    dist.mkdir(parents=True)
    script = runpy.run_path(str(ROOT / "watch-download.py"))
    return script["DownloadWatcher"](root), audio, dist / "current-download.json"


def test_idle_watcher_skips_scans_and_writes(tmp_path, monkeypatch):
    watcher, audio, snapshot = make_watcher(tmp_path)
    watcher.tick(100)
    assert snapshot.read_text() == '{"id": null}'
    before = snapshot.stat()

    def unexpected_scan(path, pattern):
        raise AssertionError(f"Unexpected scan of {path} for {pattern}")

    monkeypatch.setattr(Path, "glob", unexpected_scan)
    watcher.tick(101)
    watcher.tick(102)
    after = snapshot.stat()
    assert (after.st_mtime_ns, after.st_ino) == (before.st_mtime_ns, before.st_ino)


def test_watcher_tracks_in_place_updates_and_expiration(tmp_path):
    watcher, audio, snapshot = make_watcher(tmp_path)
    first = audio / "1.mp3.part"
    second = audio / "2.mp3.part"
    first.touch()
    second.touch()
    os.utime(first, (90, 90))
    os.utime(second, (100, 100))
    directory_mtime = audio.stat().st_mtime_ns
    watcher.tick(100)
    assert snapshot.read_text() == '{"id": "2"}'

    first.write_bytes(b"more")
    os.utime(first, (155, 155))
    assert audio.stat().st_mtime_ns == directory_mtime
    watcher.tick(155)
    assert snapshot.read_text() == '{"id": "1"}'
    watcher.tick(214)
    assert snapshot.read_text() == '{"id": "1"}'
    watcher.tick(215)
    assert snapshot.read_text() == '{"id": null}'


def test_watcher_republishes_after_dist_rebuild(tmp_path):
    watcher, audio, snapshot = make_watcher(tmp_path)
    (audio / "1.mp3.part").touch()
    now = time.time()
    watcher.tick(now)
    snapshot.unlink()
    snapshot.parent.rmdir()
    watcher.tick(now + 1)
    assert not snapshot.parent.exists()
    snapshot.parent.mkdir()
    watcher.tick(now + 2)
    assert snapshot.read_text() == '{"id": "1"}'


def test_watcher_discovers_new_partials_after_idle_tick(tmp_path):
    watcher, audio, snapshot = make_watcher(tmp_path)
    watcher.tick(100)
    partial = audio / "3.mp3.part"
    partial.touch()
    os.utime(partial, (101, 101))
    os.utime(audio, (101, 101))
    watcher.tick(101)
    assert snapshot.read_text() == '{"id": "3"}'
    partial.unlink()
    watcher.tick(102)
    assert snapshot.read_text() == '{"id": null}'
