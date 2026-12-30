import sqlite3
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

from backend.read_cache import ReadCache
from backend.routes import recommendations
from backend.routes.recommendations import recommendation_routes
from backend.storage import Archive


def client_for(archive):
    app = FastAPI()
    app.include_router(recommendation_routes(archive))
    return TestClient(app)


def add_track(archive, con, name, *, missing=False):
    filename = f"{name}.mp3"
    if not missing:
        (archive.audio / filename).touch()
    con.execute(
        """INSERT INTO tracks (id, title, artist, audio_file, permalink_url, added_at)
           VALUES (?, ?, 'Artist', ?, ?, '2026-01-01')""",
        (name, name, filename, f"https://soundcloud.com/artist/{name}"),
    )


def test_playable_selections_follow_recent_and_past_listening(tmp_path):
    archive = Archive(tmp_path)
    client = client_for(archive)
    assert client.get("/api/recommendations").json() == {"items": []}
    today = datetime.now(timezone.utc)
    with archive.connect() as con:
        for name in ("repeat", "recent", "forgotten", "new", "sets", "missing"):
            add_track(archive, con, name, missing=name == "missing")
        con.execute("UPDATE tracks SET permalink_url = permalink_url || '/mix' WHERE id='sets'")
        events = [
            ("repeat", 0, 60),
            ("repeat", 1, 60),
            ("recent", 2, 100),
            ("recent", 60, 300),
            ("forgotten", 60, 90),
            ("removed", 0, 420),
        ]
        for index, (track, days, seconds) in enumerate(events):
            started = (today - timedelta(days=days)).isoformat()
            con.execute(
                "INSERT INTO listening_events VALUES (?, ?, ?, ?)",
                (str(index), track, started, seconds),
            )
    items = client.get("/api/recommendations").json()["items"]
    assert {item["title"]: [t["id"] for t in item["tracks"]] for item in items} == {
        "На повторе": ["repeat", "recent"],
        "Давно не слушали": ["forgotten"],
        "Ещё не слушали": ["new"],
    }
    for item in items:
        for track in item["tracks"]:
            assert track["downloaded"] and "artwork_url" in track
            assert (
                not {"audio_file", "artwork_file", "selection", "lifetime", "recent"} & track.keys()
            )


def test_selection_limit_applies_after_skipping_missing_files(tmp_path):
    archive = Archive(tmp_path)
    with archive.connect() as con:
        for index in range(25):
            add_track(archive, con, str(100 + index), missing=index >= 22)
    items = client_for(archive).get("/api/recommendations").json()["items"]
    assert len(items) == 1
    assert [t["id"] for t in items[0]["tracks"]] == [str(i) for i in range(121, 101, -1)]


def test_selections_refresh_after_plays_and_file_removal(tmp_path):
    archive = Archive(tmp_path)
    reads = ReadCache(archive.db_path)
    app = FastAPI(lifespan=reads.lifespan)
    app.include_router(recommendation_routes(archive, reads))
    with archive.connect() as con:
        add_track(archive, con, "test")
    with (
        TestClient(app) as client,
        patch.object(recommendations, "selections", wraps=recommendations.selections) as build,
    ):
        assert client.get("/api/recommendations").json()["items"][0]["title"] == "Ещё не слушали"
        with archive.connect() as con:
            con.execute("INSERT INTO runs (started_at, status) VALUES ('now', 'completed')")
            con.execute("INSERT INTO settings VALUES ('likes_revision', 'changed')")
        assert client.get("/api/recommendations").json()["items"][0]["title"] == "Ещё не слушали"
        assert build.call_count == 1
        with archive.connect() as con:
            con.execute("UPDATE tracks SET title='Renamed' WHERE id='test'")
        result = client.get("/api/recommendations").json()
        assert result["items"][0]["tracks"][0]["title"] == "Renamed"
        assert build.call_count == 2
        with archive.connect() as con:
            con.execute(
                "INSERT INTO listening_events VALUES ('play', 'test', ?, 60)",
                (datetime.now(timezone.utc).isoformat(),),
            )
        assert client.get("/api/recommendations").json()["items"][0]["title"] == "На повторе"
        (archive.audio / "test.mp3").unlink()
        assert client.get("/api/recommendations").json() == {"items": []}


def test_stops_reading_rows_after_last_group_fills(tmp_path, monkeypatch):
    archive = Archive(tmp_path)
    with archive.connect() as con:
        for name in ("repeat", "past", "new", "extra"):
            add_track(archive, con, name)
        con.executemany(
            "INSERT INTO listening_events VALUES (?, ?, ?, 60)",
            [("1", "repeat", "2026-02-01"), ("2", "past", "2025-01-01")],
        )
    connect = archive.connect
    visited = []

    def count_row(cursor, values):
        row = sqlite3.Row(cursor, values)
        visited.append(row["selection"])
        return row

    @contextmanager
    def counting_connection():
        with connect() as con:
            con.row_factory = count_row
            yield con

    monkeypatch.setattr(archive, "connect", counting_connection)
    monkeypatch.setattr(recommendations, "MAX_TRACKS", 1)
    result = recommendations.selections(
        archive, "2026-01-01", archive.audio_files.snapshot(), archive.artwork_files.snapshot()
    )
    assert [len(group["tracks"]) for group in result["items"]] == [1, 1, 1]
    assert visited == [0, 1, 2]
