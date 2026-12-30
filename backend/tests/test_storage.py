import sqlite3
from concurrent.futures import Future, ThreadPoolExecutor
from threading import Event

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from backend import read_cache
from backend.storage import Archive, safe_file


def test_fresh_database_has_read_indexes(tmp_path):
    with Archive(tmp_path).connect() as con:
        assert con.execute("PRAGMA synchronous").fetchone()[0] == 2  # FULL
        for index, columns in {
            "run_tracks_run_status": ["run_id", "status"],
            "run_tracks_status_track": ["status", "track_id"],
            "listening_events_range": ["started_at", "track_id", "seconds"],
            "tracks_library_catalog": [None, "added_at", "id", "audio_file"],
        }.items():
            assert [r["name"] for r in con.execute(f"PRAGMA index_info({index})")] == columns


@pytest.mark.parametrize("fail", [False, True])
def test_concurrent_cache_misses_share_one_build_and_retry_after_error(tmp_path, monkeypatch, fail):
    cache = read_cache.ReadCache(Archive(tmp_path).db_path)
    waiting = Event()
    calls = []

    class ObservedFuture(Future):
        def result(self, timeout=None):
            waiting.set()
            return super().result(timeout)

    monkeypatch.setattr(read_cache, "Future", ObservedFuture)

    def build():
        calls.append(1)
        assert waiting.wait(3)
        if fail:
            raise ValueError("failed build")
        return "shared"

    with TestClient(FastAPI(lifespan=cache.lifespan)), ThreadPoolExecutor(2) as pool:
        requests = [pool.submit(cache.get, "key", build) for _ in range(2)]
        for request in requests:
            if fail:
                with pytest.raises(ValueError, match="failed build"):
                    request.result(5)
            else:
                assert request.result(5) == "shared"
        assert len(calls) == 1
        assert cache.get("key", lambda: "retry") == ("retry" if fail else "shared")


def test_cache_does_not_publish_an_old_build_after_a_commit(tmp_path):
    archive = Archive(tmp_path)
    cache = read_cache.ReadCache(archive.db_path)
    entered, release = Event(), Event()

    def slow():
        entered.set()
        assert release.wait(5)
        return "old"

    with TestClient(FastAPI(lifespan=cache.lifespan)), ThreadPoolExecutor(1) as pool:
        assert cache.get("key", lambda: "default") == "default"
        pending = pool.submit(cache.get, "key", slow, domain="catalog")
        try:
            assert entered.wait(3)
            with archive.connect() as con:
                con.execute("""INSERT INTO tracks (id, title, artist, permalink_url, added_at)
                               VALUES ('1', 'Track', 'Artist', 'url', '2026')""")
            assert cache.get("key", lambda: "new", domain="catalog") == "new"
            assert cache.get("key", lambda: "refreshed") == "refreshed"
        finally:
            release.set()
        assert pending.result(3) == "old"
        assert cache.get("key", lambda: "unexpected", domain="catalog") == "new"


def test_database_transactions_commit_rollback_and_close(tmp_path):
    archive = Archive(tmp_path)
    with archive.connect() as committed:
        committed.execute("INSERT INTO settings VALUES ('profile_url', 'saved')")
    with pytest.raises(sqlite3.ProgrammingError):
        committed.execute("SELECT 1")

    with pytest.raises(RuntimeError):
        with archive.connect() as rolled_back:
            rolled_back.execute("UPDATE settings SET value='lost'")
            raise RuntimeError("rollback")
    with pytest.raises(sqlite3.ProgrammingError):
        rolled_back.execute("SELECT 1")
    with archive.connect() as con:
        assert con.execute("SELECT value FROM settings").fetchone()[0] == "saved"


def test_legacy_schema_migrates_without_losing_archive(tmp_path):
    db_path = tmp_path / "lostcloud.sqlite3"
    with sqlite3.connect(db_path) as con:
        con.execute("""CREATE TABLE tracks (
          id TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL,
          duration REAL, artwork_source TEXT, artwork_file TEXT, permalink_url TEXT NOT NULL,
          audio_file TEXT, downloaded_at TEXT, added_at TEXT NOT NULL
        )""")
        con.execute(
            "INSERT INTO tracks (id,title,artist,permalink_url,added_at) VALUES ('1','Saved','Artist','https://soundcloud.com/a/one','2026-01-01')"
        )
        con.executescript("""
            CREATE INDEX tracks_library_order ON tracks (added_at DESC, id DESC)
              WHERE permalink_url NOT LIKE '%/sets/%';
            CREATE TABLE listening_events (
                event_id TEXT PRIMARY KEY, track_id TEXT, started_at TEXT, seconds INTEGER
            );
            CREATE INDEX listening_events_started_at ON listening_events (started_at);
            INSERT INTO listening_events VALUES ('legacy-play', '1', '2026-01-01T00:00:00Z', 12);
        """)
    archive = Archive(tmp_path)
    Archive(tmp_path)  # Repeated startup must keep the same data and migration.
    with archive.connect() as con:
        indexes = {r[0] for r in con.execute("SELECT name FROM sqlite_master WHERE type='index'")}
        assert {"tracks_library_catalog", "listening_events_range"} <= indexes
        assert not {"tracks_library_order", "listening_events_started_at"} & indexes
        row = con.execute("SELECT * FROM tracks").fetchone()
        assert row["title"] == "Saved"
        assert row["availability"] == "unknown"
        assert (
            con.execute(
                "SELECT seconds FROM listening_events WHERE event_id='legacy-play'"
            ).fetchone()[0]
            == 12
        )


def test_archive_files_stay_within_their_directory(tmp_path):
    folder = tmp_path / "audio"
    folder.mkdir()
    (tmp_path / "outside.mp3").write_bytes(b"outside")
    (folder / "saved.mp3").write_bytes(b"audio")
    assert safe_file(folder, "saved.mp3") == folder / "saved.mp3"
    for filename in (None, "", "../outside.mp3", str(tmp_path / "outside.mp3"), "missing.mp3"):
        assert safe_file(folder, filename) is None
    try:
        (folder / "linked.mp3").symlink_to(tmp_path / "outside.mp3")
        alias = tmp_path / "alias"
        alias.symlink_to(folder, target_is_directory=True)
    except OSError:
        pytest.skip("Symlinks unavailable on this host")
    assert safe_file(folder, "linked.mp3") is None
    assert safe_file(alias, "saved.mp3") == folder / "saved.mp3"
    assert safe_file(alias, "linked.mp3") is None


def test_optional_orjson_is_used_only_on_cache_build_and_falls_back(tmp_path, monkeypatch):
    from unittest.mock import Mock

    cache = read_cache.ReadCache(Archive(tmp_path).db_path)
    optional = Mock()
    optional.dumps.side_effect = [b'{"ok":true}', TypeError("oversized integer")]
    monkeypatch.setattr(read_cache, "orjson", optional)
    with TestClient(FastAPI(lifespan=cache.lifespan)):
        for _ in range(2):
            assert cache.json("key", lambda: {"ok": True}).body == b'{"ok":true}'
        optional.dumps.assert_called_once_with({"ok": True})
        assert cache.json(None, lambda: 10**30).body == str(10**30).encode()
        monkeypatch.setattr(read_cache, "orjson", None)
        assert cache.json(None, lambda: ["тест"]).body == '["тест"]'.encode()
