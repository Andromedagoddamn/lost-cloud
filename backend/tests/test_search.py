import sqlite3
from pathlib import Path
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from backend import provider
from backend.app import create_app


class SearchProvider:
    calls = []

    @classmethod
    def search_tracks(cls, q, offset, limit):
        cls.calls.append((q, offset, limit))
        return (
            [
                dict(
                    id="123",
                    title="Song",
                    artist="Author",
                    duration=12.5,
                    artwork_url=None,
                    permalink_url="https://soundcloud.com/a/b",
                    released_at=None,
                )
            ],
            offset == 0,
        )

    @staticmethod
    def download(track, token, directory):
        (Path(directory) / "123.mp3").write_bytes(b"audio")
        return "123.mp3", {}


def test_search_registers_playable_track_without_liking_or_redownloading(tmp_path):
    SearchProvider.calls = []
    client = TestClient(create_app(tmp_path, SearchProvider))
    response = client.get("/api/search/tracks", params={"q": " song ", "limit": 1})
    assert response.status_code == 200
    assert response.json()["next_offset"] == 1
    assert response.json()["items"][0]["artist"] == "Author"
    assert response.json()["items"][0]["duration"] == 12.5
    assert SearchProvider.calls == [("song", 0, 1)]
    assert client.get("/api/audio/123").content == b"audio"
    client.get("/api/search/tracks", params={"q": "song", "offset": 1, "limit": 1})
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        assert con.execute("select audio_file from artist_tracks").fetchone()[0] == "123.mp3"
        assert con.execute("select count(*) from tracks").fetchone()[0] == 0
    assert (
        client.get("/api/search/tracks", params={"q": "song", "offset": 1}).json()["next_offset"]
        is None
    )


def test_search_validation_and_safe_errors(tmp_path):
    client = TestClient(create_app(tmp_path, SearchProvider))
    for params in ({}, {"q": "  "}, {"q": "x", "limit": 201}, {"q": "x", "offset": -1}):
        assert client.get("/api/search/tracks", params=params).status_code == 422

    class Broken:
        @staticmethod
        def search_tracks(*args):
            raise RuntimeError("secret token")

    response = TestClient(create_app(tmp_path / "other", Broken)).get("/api/search/tracks?q=x")
    assert response.status_code == 502
    assert "secret token" not in response.text


@pytest.mark.parametrize("status", [401, 403])
def test_provider_normalizes_soundcloud_response_after_client_id_fallback(monkeypatch, status):
    class IE:
        _API_V2_BASE = "https://api-v2.soundcloud.com/"

        def __init__(self, ydl):
            pass

        def initialize(self):
            pass

        def _call_api(self, url, ident, query, headers):
            assert url.endswith("/search/tracks")
            assert query["offset"] == 3
            return {
                "collection": [
                    {
                        "id": 42,
                        "title": "T",
                        "duration": 12345,
                        "user": {"username": "U", "avatar_url": "https://i.sndcdn.com/a"},
                        "permalink_url": "https://soundcloud.com/u/t",
                    },
                    {"id": 43, "permalink_url": "https://evil.example/x"},
                ],
                "next_href": "ignored",
            }

    monkeypatch.setattr(provider.HTTP, "get", Mock(return_value=Mock(status_code=status)))
    monkeypatch.setattr(provider, "SoundcloudUserIE", IE)
    items, has_next = provider.search_tracks("abc", 3, 10)
    assert has_next and len(items) == 1
    assert (items[0]["artist"], items[0]["duration"]) == ("U", 12.345)


def test_save_search_result_only_in_local_library(tmp_path):
    from backend.storage import Archive
    from backend.sync import SyncService

    class LocalProvider(SearchProvider):
        @staticmethod
        def likes(profile, token):
            return []

    client = TestClient(create_app(tmp_path, LocalProvider))
    assert client.put("/api/library/tracks/123").status_code == 404
    client.get("/api/search/tracks?q=song")
    assert client.put("/api/library/tracks/123").json() == {"in_library": True}
    assert client.put("/api/library/tracks/123").status_code == 200
    archive = Archive(tmp_path)
    with archive.connect() as con:
        run = con.execute("INSERT INTO runs (started_at,status) VALUES ('now','running')").lastrowid
    service = SyncService(archive, LocalProvider)
    service.lock.acquire()
    service.run(run, "https://soundcloud.com/test", None)
    with archive.connect() as con:
        assert (
            con.execute("SELECT status FROM runs WHERE id=?", (run,)).fetchone()[0] == "completed"
        )
        assert tuple(
            con.execute("SELECT liked_at, likes_position, local_only FROM tracks").fetchone()
        ) == (None, None, 1)
    (item,) = client.get("/api/tracks/snapshot").json()["items"]
    assert item["id"] == "123" and item["downloaded"]
    assert client.get("/api/audio/123").content == b"audio"
    (result,) = client.get("/api/search/tracks?q=song").json()["items"]
    assert result["in_library"] and not result["liked"]


def test_repeated_search_skips_writes_and_refreshes_nullable_metadata(tmp_path):
    class Provider(SearchProvider):
        release = None

        @classmethod
        def search_tracks(cls, *args):
            items, more = super().search_tracks(*args)
            items[0]["released_at"] = cls.release
            return items, more

    path = "/api/search/tracks?q=song"
    with (
        TestClient(create_app(tmp_path, Provider)) as client,
        sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con,
    ):
        # Record even an identical UPDATE.
        con.executescript("""
            CREATE TABLE updates (release INTEGER);
            CREATE TRIGGER record_update AFTER UPDATE ON artist_tracks
            BEGIN INSERT INTO updates VALUES (new.released_at); END;
        """)
        assert client.get(path).status_code == 200
        version = con.execute("PRAGMA data_version").fetchone()
        assert client.get(path).status_code == 200
        assert con.execute("PRAGMA data_version").fetchone() == version
        for release in (123, 123, None):
            Provider.release = release
            assert client.get(path).status_code == 200
        assert con.execute("SELECT * FROM updates").fetchall() == [(123,), (None,)]


def test_search_checks_local_files_without_following_external_symlinks(tmp_path):
    with TestClient(create_app(tmp_path, SearchProvider)) as client:
        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
            con.execute("""INSERT INTO tracks
                (id,title,artist,permalink_url,added_at,audio_file,artwork_file)
                VALUES ('123','Song','Author','url','now','song.mp3','cover.jpg')""")
        audio = tmp_path / "audio/song.mp3"
        cover = tmp_path / "artwork/cover.jpg"
        outside = tmp_path / "outside"
        outside.touch()
        audio.symlink_to(outside)
        cover.symlink_to(outside)
        path = "/api/search/tracks?q=song"
        (item,) = client.get(path).json()["items"]
        assert item["in_library"] and not item["downloaded"] and item["artwork_url"] is None
        for file in (audio, cover):
            file.unlink()
            file.touch()
        (item,) = client.get(path).json()["items"]
        assert item["downloaded"] and item["artwork_url"] == "/api/artwork/123"
