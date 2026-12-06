import sqlite3

import pytest

from backend.storage import Archive, safe_file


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
    archive = Archive(tmp_path)
    with archive.connect() as con:
        con.execute(
            """INSERT INTO listening_events (event_id, track_id, started_at, seconds)
               VALUES ('legacy-play', '1', '2026-01-01T00:00:00.000000+00:00', 12)"""
        )
    Archive(tmp_path)  # Repeated startup must keep the same data and migration.
    with archive.connect() as con:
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
    except OSError:
        pytest.skip("Symlinks unavailable on this host")
    assert safe_file(folder, "linked.mp3") is None
