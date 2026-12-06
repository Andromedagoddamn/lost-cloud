import sqlite3
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event

import pytest
from fastapi.testclient import TestClient

from backend.app import create_app


@pytest.mark.parametrize("kind", ["audio", "artwork"])
def test_concurrent_requests_download_artist_media_once(tmp_path, kind):
    started = Event()
    release = Event()
    duplicate = Event()

    class Provider:
        calls = 0

        @classmethod
        def write_file(cls, track_id, directory, extension):
            cls.calls += 1
            if cls.calls > 1:
                duplicate.set()
            started.set()
            if not release.wait(5):
                raise RuntimeError("Download did not resume")
            name = f"{track_id}.{extension}"
            (Path(directory) / name).write_bytes(b"media")
            return name

        @classmethod
        def download(cls, track, token, directory):
            return cls.write_file(track["id"], directory, "mp3"), {}

        @classmethod
        def artwork(cls, url, track_id, directory):
            return cls.write_file(track_id, directory, "jpg")

    client = TestClient(create_app(tmp_path, Provider))
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        con.execute(
            """INSERT INTO artist_tracks (id, title, artist, artwork_url, permalink_url)
               VALUES ('1', 'Track', 'Artist', 'https://i1.sndcdn.com/image.jpg',
                       'https://soundcloud.com/artist/track')"""
        )

    with ThreadPoolExecutor(max_workers=2) as pool:
        first = pool.submit(client.get, f"/api/{kind}/1")
        try:
            assert started.wait(3)
            second = pool.submit(client.get, f"/api/{kind}/1")
            assert not duplicate.wait(0.25)
        finally:
            release.set()
        assert first.result(timeout=5).content == b"media"
        assert second.result(timeout=5).content == b"media"
    assert Provider.calls == 1
