import os
import sqlite3
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import nullcontext
from pathlib import Path
from threading import Event
from unittest.mock import MagicMock, Mock

import pytest
from fastapi.testclient import TestClient

from backend import provider
from backend.app import create_app
from backend.media import MediaFiles
from backend.routes import media
from backend.storage import Archive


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


def test_slow_download_does_not_block_another_track(tmp_path):
    started, release = Event(), Event()

    class Provider:
        @staticmethod
        def download(track, token, directory):
            if track["id"] == "1":
                started.set()
                assert release.wait(5)
            name = track["id"] + ".mp3"
            (directory / name).write_bytes(track["id"].encode())
            return name, {}

    with TestClient(create_app(tmp_path, Provider)) as client:
        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
            con.executemany(
                "INSERT INTO artist_tracks(id,title,artist,permalink_url) VALUES(?,?,?,?)",
                [(i, f"Track {i}", "Artist", f"https://soundcloud.com/a/{i}") for i in ("1", "2")],
            )
        with ThreadPoolExecutor(2) as pool:
            slow = pool.submit(client.get, "/api/audio/1")
            try:
                assert started.wait(3)
                for _ in range(2):
                    assert pool.submit(client.get, "/api/audio/2").result(3).content == b"2"
            finally:
                release.set()
            assert slow.result(3).content == b"1"


def test_levels_survive_restart_and_invalidate_when_audio_changes(tmp_path, monkeypatch):
    analyze = Mock(side_effect=[b"original", b"updated"])
    monkeypatch.setattr(media, "amplitude_envelope", analyze)
    with TestClient(create_app(tmp_path)) as client:
        source = tmp_path / "audio" / "1.mp3"
        source.write_bytes(b"track")
        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as db:
            db.execute(
                """INSERT INTO tracks (id, title, artist, permalink_url, audio_file, added_at)
                   VALUES ('1', 'Track', 'Artist', 'url', '1.mp3', '2026')"""
            )
        assert client.get("/api/levels/1").content == b"original"
    [blob] = (tmp_path / "levels").rglob("*.bin")
    assert blob.read_bytes() == b"original"
    with TestClient(create_app(tmp_path)) as client:
        assert client.get("/api/levels/1").content == b"original"
        analyze.assert_called_once_with(source)
        mtime = source.stat().st_mtime_ns
        source.write_bytes(b"longer track")
        os.utime(source, ns=(mtime, mtime))
        assert client.get("/api/levels/1").content == b"updated"
        assert analyze.call_count == 2


def test_levels_share_cold_analysis_and_bypass_busy_slots(tmp_path, monkeypatch):
    cache = media.AmplitudeCache(tmp_path / "levels")
    disk, memory, first, second = [tmp_path / name for name in ("disk", "memory", "a", "b")]
    for path in (disk, memory, first, second):
        path.touch()
    started = {first: Event(), second: Event()}
    joined, release = Event(), Event()

    class ObservedFuture(Future):
        def result(self, timeout=None):
            joined.set()
            return super().result(timeout)

    def analyze(path):
        if path in started:
            started[path].set()
            assert release.wait(5)
        return path.name.encode()

    monkeypatch.setattr(media, "Future", ObservedFuture)
    measure = Mock(side_effect=analyze)
    monkeypatch.setattr(media, "amplitude_envelope", measure)
    assert media.AmplitudeCache(cache.directory).get(disk) == b"disk"
    assert cache.get(memory) == b"memory"
    with ThreadPoolExecutor(4) as pool:
        owner = pool.submit(cache.get, first)
        try:
            assert started[first].wait(2)
            waiter = pool.submit(cache.get, first)
            assert joined.wait(2)
            other = pool.submit(cache.get, second)
            assert started[second].wait(2)
            assert pool.submit(cache.get, memory).result(2) == b"memory"
            assert pool.submit(cache.get, disk).result(2) == b"disk"
        finally:
            release.set()
        assert owner.result(2) == waiter.result(2) == b"a"
        assert other.result(2) == b"b"
    assert measure.call_count == 4


def test_levels_retry_after_failure_and_work_without_disk_cache(tmp_path, monkeypatch):
    source = tmp_path / "1.mp3"
    source.touch()
    cache = media.AmplitudeCache(tmp_path / "levels")
    cache.directory.touch()  # A non-directory prevents cache reads and writes.
    analyze = Mock(side_effect=[OSError("ffmpeg failed"), b"levels"])
    monkeypatch.setattr(media, "amplitude_envelope", analyze)
    with pytest.raises(OSError, match="ffmpeg failed"):
        cache.get(source)
    assert cache.get(source) == cache.get(source) == b"levels"
    assert analyze.call_count == 2


def test_levels_cleanup_removes_oldest_blob_in_bucket(tmp_path, monkeypatch):
    source = tmp_path / "1.mp3"
    source.touch()
    directory = tmp_path / "levels"
    monkeypatch.setattr(media, "LEVELS_PER_BUCKET", 2)
    monkeypatch.setattr(media, "amplitude_envelope", lambda path: b"levels")
    assert media.AmplitudeCache(directory).get(source) == b"levels"
    [blob] = directory.rglob("*.bin")
    blob.unlink()
    old, recent = blob.parent / "old.bin", blob.parent / "recent.bin"
    old.touch()
    os.utime(old, (1, 1))
    recent.touch()
    assert media.AmplitudeCache(directory).get(source) == b"levels"
    assert set(blob.parent.iterdir()) == {recent, blob}


def test_archived_artwork_uses_one_query(tmp_path, monkeypatch):
    archive = Archive(tmp_path)
    target = archive.artwork / "1.jpg"
    target.write_bytes(b"art")
    files = MediaFiles(archive, provider)
    queries = []
    with archive.connect() as db:
        db.execute(
            """INSERT INTO tracks (id, title, artist, permalink_url, artwork_file, added_at)
               VALUES ('1', 'Track', 'Artist', 'url', '1.jpg', '2026')"""
        )
        db.set_trace_callback(queries.append)
        monkeypatch.setattr(archive, "connect", lambda: nullcontext(db))
        assert files.artwork_path("1") == target
        assert len(queries) == 1
        assert "FROM tracks" in queries[0]


@pytest.mark.parametrize("fail", [False, True])
def test_artwork_is_published_atomically_and_cleans_up(tmp_path, monkeypatch, fail):
    target = tmp_path / "1.jpg"
    target.write_bytes(b"old")
    get = MagicMock()
    response = get.return_value.__enter__.return_value
    response.status_code = 200
    response.headers = {"Content-Type": "image/jpeg; charset=binary"}
    response.iter_content.return_value = [b"complete ", b"image"]
    monkeypatch.setattr(provider.HTTP, "get", get)
    replace = os.replace
    observed = []

    def publish(source, destination):
        source = Path(source)
        observed.append((source.parent, source.read_bytes(), destination, target.read_bytes()))
        if fail:
            raise OSError("replace failed")
        replace(source, destination)

    monkeypatch.setattr(os, "replace", publish)
    result = provider.artwork("https://i1.sndcdn.com/art.jpg", "1", tmp_path)
    assert get.call_args.kwargs["allow_redirects"] is False
    assert get.call_args.kwargs["stream"] is True
    assert observed == [(tmp_path, b"complete image", target, b"old")]
    assert result == (None if fail else "1.jpg")
    assert target.read_bytes() == (b"old" if fail else b"complete image")
    assert list(tmp_path.iterdir()) == [target]
