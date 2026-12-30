import json
from concurrent.futures import ThreadPoolExecutor
from threading import Event, current_thread
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from backend import sync
from backend.app import create_app
from backend.storage import Archive
from backend.sync import SyncService


@pytest.fixture
def archive(tmp_path, monkeypatch):
    monkeypatch.setenv("LOSTCLOUD_ROOT", str(tmp_path))
    result = Archive(tmp_path / "data")
    with result.connect() as con:
        con.execute("INSERT INTO settings VALUES ('profile_url', 'https://soundcloud.com/demo')")
        con.executemany(
            """INSERT INTO tracks (id, title, artist, permalink_url, added_at)
                VALUES (?, 'Title', 'Artist', 'https://soundcloud.com/demo/t', 'now')""",
            [("1",), ("2",)],
        )
    return result


def test_download_writes_only_transitions_and_clears_after_errors(archive, tmp_path, monkeypatch):
    dist = tmp_path / "frontend/dist"
    dist.mkdir(parents=True)
    file = dist / "current-download.json"
    real_write = sync.atomic_write
    published = []

    def observe(path, content):
        real_write(path, content)
        published.append(json.loads(file.read_bytes())["id"])

    def download(track, token, audio):
        ident = track["id"]
        assert json.loads(file.read_bytes()) == {"id": ident}
        if ident == "2":
            raise RuntimeError("unavailable")
        (audio / "1.mp3").write_bytes(b"audio")
        return "1.mp3", {}

    monkeypatch.setattr(sync, "atomic_write", observe)
    service = SyncService(archive, Mock(download=download))
    service.set_current_download(None)
    service.set_current_download("3")
    service.set_current_download("3")
    for ident, expected in (("1", "downloaded"), ("2", "failed")):
        track = {"id": ident, "title": "Title", "artist": "Artist", "permalink_url": "url"}
        assert service.download_audio(ident, track, None)[0] == expected
        assert service.current_download is None
        assert json.loads(file.read_bytes()) == {"id": None}
    service.set_current_download(None)
    assert published == ["3", "1", None, "2", None]
    assert list(dist.iterdir()) == [file]


def test_absent_or_read_only_dist_does_not_break_sync(archive, tmp_path, monkeypatch):
    service = SyncService(archive, None)
    service.set_current_download("1")
    assert not (tmp_path / "frontend").exists()
    service.dist.mkdir(parents=True)
    monkeypatch.setattr(sync, "atomic_write", Mock(side_effect=PermissionError))
    service.set_current_download(None)
    assert service.current_download is None


def test_lifespan_clears_an_interrupted_download_only_once(archive, tmp_path, monkeypatch):
    file = tmp_path / "frontend/dist/current-download.json"
    file.parent.mkdir(parents=True)
    file.write_text('{"id":"123"}')
    publish = Mock(wraps=sync.atomic_write)
    monkeypatch.setattr(sync, "atomic_write", publish)
    for _ in range(2):
        with TestClient(create_app(archive.data)):
            assert json.loads(file.read_bytes()) == {"id": None}
    publish.assert_called_once()


def test_lifespan_refresh_is_opt_in_and_joins_worker(archive, tmp_path, monkeypatch):
    ready = Event()
    threads = []
    dist = tmp_path / "frontend/dist"
    dist.mkdir(parents=True)
    write = sync.atomic_write

    def observe(path, content):
        write(path, content)
        ready.set()

    def likes(profile, token):
        threads.append(current_thread())
        assert profile == "https://soundcloud.com/demo" and token is None
        return [{"id": "2"}, {"id": "1"}]

    monkeypatch.setattr(sync, "atomic_write", observe)
    provider = Mock(likes=likes)
    with TestClient(create_app(archive.data, provider)):
        pass
    assert not threads
    monkeypatch.setenv("LOSTCLOUD_EMBED_LIKES_ORDER", "1")
    with TestClient(create_app(archive.data, provider)) as client:
        assert ready.wait(5)
        assert client.get("/api/status").json()["likes_revision"]
        assert json.loads((dist / "likes-order.json").read_bytes()) == {"ids": ["2", "1"]}
    assert len(threads) == 1 and not threads[0].is_alive()
    with archive.connect() as con:
        assert dict(con.execute("SELECT id,likes_position FROM tracks")) == {"2": 0, "1": 1}


@pytest.mark.parametrize("change", ["profile", "completed", "running", "shutdown"])
def test_refresh_drops_stale_data_without_blocking_manual_sync(archive, change):
    entered, release, stop = Event(), Event(), Event()

    def likes(profile, token):
        entered.set()
        assert release.wait(5)
        return [{"id": "1"}]

    service = SyncService(archive, Mock(likes=likes))
    with service.lock:
        assert not service.refresh_likes_order(stop)
    assert not entered.is_set()
    with ThreadPoolExecutor(1) as pool:
        result = pool.submit(service.refresh_likes_order, stop)
        try:
            assert entered.wait(5)
            with service.while_idle("busy"), archive.connect() as con:
                if change == "shutdown":
                    stop.set()
                elif change == "profile":
                    con.execute("UPDATE settings SET value='other' WHERE key='profile_url'")
                else:
                    con.execute("INSERT INTO runs (started_at,status) VALUES ('now',?)", (change,))
        finally:
            release.set()
        assert result.result(5) is False
    if change == "running":
        entered.clear()
        assert not service.refresh_likes_order(stop)
        assert not entered.is_set()
    with archive.connect() as con:
        assert con.execute("SELECT count(likes_position) FROM tracks").fetchone()[0] == 0
