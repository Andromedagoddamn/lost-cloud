import sqlite3
import time
from pathlib import Path
from threading import Event
from unittest.mock import patch

import pytest
from fastapi.testclient import TestClient

from backend.app import create_app
from backend.provider import ProviderError
from backend.routes import library


class FakeProvider:
    entries = [
        {
            "id": "101",
            "title": "First",
            "artist": "Неизвестный исполнитель",
            "duration": None,
            "artwork_source": "https://i1.sndcdn.com/image.jpg",
            "permalink_url": "https://soundcloud.com/a/first",
        },
        {
            "id": "102",
            "title": "Second",
            "artist": "Artist",
            "duration": 55,
            "artwork_source": None,
            "permalink_url": "https://soundcloud.com/a/second",
        },
    ]
    attempts = []
    fail = True

    @classmethod
    def likes(cls, profile, token):
        yield from (entry.copy() for entry in cls.entries)

    @classmethod
    def download(cls, track, token, directory):
        cls.attempts.append(track["id"])
        if cls.fail and track["id"] == "102":
            raise RuntimeError("should never expose " + (token or ""))
        name = track["id"] + ".mp3"
        (Path(directory) / name).write_bytes(b"0123456789")
        return name, {"artist": "Real artist", "duration": 83}

    @staticmethod
    def artwork(url, ident, directory):
        if not url:
            return None
        name = ident + ".jpg"
        (Path(directory) / name).write_bytes(b"jpeg")
        return name


def wait(client):
    for _ in range(200):
        if not client.get("/api/status").json()["sync_running"]:
            return
        time.sleep(0.01)
    raise AssertionError("worker did not finish")


def test_sync_statistics_counts_all_history_and_limits_recent_runs(tmp_path):
    client = TestClient(create_app(tmp_path))
    empty = client.get("/api/sync/statistics").json()
    assert empty["total_runs"] == 0
    assert empty["recent_runs"] == []
    assert empty["outcomes"]["downloaded"] == {"events": 0, "unique_tracks": 0}

    started_at = "2026-01-01T00:00:00+00:00"
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        con.executemany(
            "INSERT INTO runs (started_at, status) VALUES (?, ?)",
            [(started_at, "completed")] * 100 + [(started_at, "failed"), (started_at, "running")],
        )
        con.executemany(
            """INSERT INTO run_tracks (run_id, track_id, title, artist, status)
               VALUES (?, ?, 'Track', 'Artist', ?)""",
            [(1, "10", "downloaded"), (101, "10", "downloaded"), (101, "11", "failed")],
        )

    summary = client.get("/api/sync/history?include_tracks=false").json()["items"]
    assert [run["id"] for run in summary] == list(range(102, 2, -1))
    assert [(run["track_count"], run["new_tracks"]) for run in summary[:2]] == [(0, 0), (2, 1)]
    assert all(run["tracks"] == [] for run in summary)

    stats = client.get("/api/sync/statistics").json()
    assert stats["total_runs"] == 102
    assert stats["run_counts"] == {"completed": 100, "failed": 1, "running": 1, "interrupted": 0}
    assert stats["outcomes"]["downloaded"] == {"events": 2, "unique_tracks": 1}
    assert stats["outcomes"]["failed"] == {"events": 1, "unique_tracks": 1}
    assert [run["id"] for run in stats["recent_runs"]] == list(range(102, 2, -1))
    assert stats["recent_runs"][0]["finished_at"] is None
    assert all(count == 0 for count in stats["recent_runs"][0]["outcomes"].values())
    assert stats["recent_runs"][1]["outcomes"]["downloaded"] == 1
    assert stats["recent_runs"][1]["outcomes"]["failed"] == 1


def test_explicit_delete_removes_files_and_prevents_redownload(tmp_path):
    FakeProvider.fail = False
    client = TestClient(create_app(tmp_path, FakeProvider))
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/a"})
    client.post("/api/sync")
    wait(client)
    assert (tmp_path / "audio/101.mp3").exists()
    assert client.delete("/api/tracks/101").status_code == 200
    assert not (tmp_path / "audio/101.mp3").exists()
    assert not (tmp_path / "artwork/101.jpg").exists()
    assert client.get("/api/audio/101").status_code == 404
    client.post("/api/sync")
    wait(client)
    assert "101" not in [t["id"] for t in client.get("/api/tracks").json()["items"]]
    assert (tmp_path / "audio/102.mp3").exists()


def test_catalog_and_status_stay_warm_after_listening_and_artist_writes(tmp_path):
    snapshot = "/api/tracks/snapshot"
    with (
        TestClient(create_app(tmp_path)) as client,
        patch.object(library, "catalog_items", wraps=library.catalog_items) as catalog,
        patch.object(library, "config", wraps=library.config) as settings,
    ):
        tag = client.get(snapshot).headers["etag"]
        initial = client.get("/api/status").json()
        assert client.get("/api/listening/statistics?days=all").json()["totals"]["count"] == 0
        event = {
            "event_id": "play",
            "track_id": "1",
            "started_at": "2020-01-01T00:00:00Z",
            "seconds": 12,
        }
        assert client.post("/api/listening/events", json=event).status_code == 201
        assert client.get(snapshot, headers={"If-None-Match": tag}).status_code == 304
        assert client.get("/api/status").json() == initial
        assert client.get("/api/listening/statistics?days=all").json()["totals"]["count"] == 1

        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
            con.execute("""INSERT INTO artist_tracks (id, title, artist, permalink_url)
                           VALUES ('1', 'Track', 'Artist', 'https://soundcloud.com/a/one')""")
        assert client.get(snapshot, headers={"If-None-Match": tag}).status_code == 304
        assert client.get("/api/status").json() == initial
        assert catalog.call_count == settings.call_count == 1

        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
            con.execute("INSERT INTO settings VALUES ('likes_revision', 'changed')")
        assert client.get("/api/status").json()["likes_revision"] == "changed"


def test_catalog_snapshot_refreshes_for_database_and_file_changes(tmp_path):
    snapshot = "/api/tracks/snapshot"
    with TestClient(create_app(tmp_path)) as client:
        (tmp_path / "audio/10.mp3").write_bytes(b"audio")
        (tmp_path / "artwork/10.png").write_bytes(b"artwork")
        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
            con.executemany(
                """INSERT INTO tracks (id, title, artist, permalink_url, audio_file,
                                       artwork_file, added_at) VALUES (?, ?, 'Artist', ?, ?, ?, '2026')""",
                [
                    ("10", "50%_mix", "https://soundcloud.com/a/one", "10.mp3", "10.png"),
                    ("2", "Artist mix", "https://soundcloud.com/a/two", None, None),
                    ("3", "Set", "https://soundcloud.com/a/sets/three", None, None),
                ],
            )
        full = client.get(snapshot)
        assert full.headers["content-encoding"] == "gzip"
        assert full.json() == client.get("/api/tracks").json()
        assert [item["id"] for item in full.json()["items"]] == ["2", "10"]
        assert client.get("/api/tracks?q=%25_").json()["total"] == 1
        assert client.get("/api/status").json()["downloaded_tracks"] == 1

        conditional = {"If-None-Match": full.headers["etag"], "Accept-Encoding": "gzip;q=0"}
        cached = client.get(snapshot, headers=conditional)
        assert cached.status_code == 304 and not cached.content

        with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
            con.execute("UPDATE tracks SET title='Edited' WHERE id='10'")
        changed = client.get(snapshot, headers=conditional)
        assert changed.status_code == 200 and "content-encoding" not in changed.headers
        assert changed.headers["etag"] != full.headers["etag"]
        assert changed.json()["items"][1]["title"] == "Edited"

        (tmp_path / "artwork/10.png").unlink()
        no_artwork = client.get(snapshot, headers={"If-None-Match": changed.headers["etag"]})
        assert no_artwork.status_code == 200
        assert no_artwork.json()["items"][1]["artwork_url"] is None
        assert no_artwork.json()["items"][1]["downloaded"]

        (tmp_path / "audio/10.mp3").unlink()
        refreshed = client.get(snapshot, headers={"If-None-Match": no_artwork.headers["etag"]})
        assert refreshed.status_code == 200
        assert not refreshed.json()["items"][1]["downloaded"]
        assert refreshed.json()["items"][1]["artwork_url"] is None
        assert client.get("/api/status").json()["downloaded_tracks"] == 0


def test_sync_retry_deduplicate_and_serve_range(tmp_path):
    FakeProvider.attempts = []
    FakeProvider.fail = True
    client = TestClient(create_app(tmp_path, FakeProvider))
    assert client.post("/api/sync").status_code == 400
    response = client.put(
        "/api/settings",
        json={"profile_url": "https://soundcloud.com/a", "oauth_token": "secret-token"},
    )
    assert response.status_code == 200 and "secret-token" not in response.text
    assert client.post("/api/sync").status_code == 200
    wait(client)
    first = client.get("/api/sync/history").json()["items"][0]
    assert [t["status"] for t in first["tracks"]] == ["downloaded", "failed"]
    assert "secret-token" not in str(first)
    result = client.get("/api/tracks?q=First").json()
    assert result["total"] == 1
    assert result["items"][0]["artist"] == "Real artist"
    assert result["items"][0]["duration"] == 83
    assert result["items"][0]["artwork_url"] == "/api/artwork/101"
    response = client.get("/api/audio/101", headers={"Range": "bytes=2-4"})
    assert response.status_code == 206 and response.content == b"234"
    assert client.get("/api/artwork/101").content == b"jpeg"
    FakeProvider.fail = False
    assert client.post("/api/sync").status_code == 200
    wait(client)
    history = client.get("/api/sync/history").json()["items"]
    assert [t["status"] for t in history[0]["tracks"]] == ["existing", "downloaded"]
    assert history[0]["new_tracks"] == 1
    assert FakeProvider.attempts == ["101", "102", "102"]
    assert client.get("/api/status").json()["downloaded_tracks"] == 2
    refreshed = client.get("/api/tracks?q=First").json()["items"][0]
    assert refreshed["artist"] == "Real artist" and refreshed["duration"] == 83
    original_entries = FakeProvider.entries
    try:
        FakeProvider.entries = FakeProvider.entries[:1]
        assert client.post("/api/sync").status_code == 200
        wait(client)
        assert client.get("/api/audio/102").status_code == 200
        assert client.get("/api/tracks").json()["total"] == 2
    finally:
        FakeProvider.entries = original_entries


@pytest.mark.parametrize("prior", ["available", "unliked", "unavailable", "unknown"])
def test_resync_restores_availability_for_archived_audio(tmp_path, prior):
    class Provider(FakeProvider):
        entries = FakeProvider.entries[:1]
        attempts = []

    client = TestClient(create_app(tmp_path, Provider))
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/a"})
    assert client.post("/api/sync").status_code == 200
    wait(client)
    assert (tmp_path / "audio/101.mp3").is_file()
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        con.execute("UPDATE tracks SET availability=? WHERE id='101'", (prior,))

    assert client.post("/api/sync").status_code == 200
    wait(client)
    assert client.get("/api/sync/history").json()["items"][0]["tracks"][0]["status"] == "existing"
    assert client.get("/api/tracks").json()["items"][0]["availability"] == "available"
    assert Provider.attempts == ["101"]


def test_settings_validation_and_token_preservation(tmp_path):
    client = TestClient(create_app(tmp_path, FakeProvider))
    for url in [
        "https://evil.example/a",
        "https://soundcloud.com/a/likes",
        "https://soundcloud.com:abc/a",
    ]:
        assert client.put("/api/settings", json={"profile_url": url}).status_code == 400
    client.put(
        "/api/settings", json={"profile_url": "https://soundcloud.com/a", "oauth_token": "private"}
    )
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/b"})
    assert "private" not in client.get("/api/status").text
    invalid = client.put("/api/settings", json={"oauth_token": "private"})
    assert invalid.status_code == 422 and "private" not in invalid.text
    assert client.get("/api/audio/does-not-exist").status_code == 404


def test_duplicate_track_id_recorded_once(tmp_path):
    class Duplicates(FakeProvider):
        entries = [FakeProvider.entries[0], FakeProvider.entries[0]]
        attempts = []
        fail = False

    client = TestClient(create_app(tmp_path, Duplicates))
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/a"})
    client.post("/api/sync")
    wait(client)
    run = client.get("/api/sync/history").json()["items"][0]
    assert Duplicates.attempts == ["101"]
    assert [item["status"] for item in run["tracks"]] == ["downloaded"]
    assert run["new_tracks"] == 1


def test_sync_lock_keeps_status_responsive(tmp_path):
    entered, release = Event(), Event()

    class Slow(FakeProvider):
        @classmethod
        def likes(cls, profile, token):
            entered.set()
            if not release.wait(timeout=5):
                raise RuntimeError("test timed out")
            return iter(())

    client = TestClient(create_app(tmp_path, Slow))
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/a"})
    try:
        assert client.post("/api/sync").status_code == 200
        assert entered.wait(timeout=3)
        assert client.get("/api/status").json()["sync_running"] is True
        assert client.post("/api/sync").status_code == 409
    finally:
        release.set()
        wait(client)


def test_sync_completion_notifies_observers_after_commit(tmp_path):
    from concurrent.futures import ThreadPoolExecutor

    entered, release = Event(), Event()

    class Slow(FakeProvider):
        @classmethod
        def likes(cls, profile, token):
            entered.set()
            assert release.wait(5)
            raise ProviderError("Listing failed")

    with TestClient(create_app(tmp_path, Slow)) as client, ThreadPoolExecutor(2) as pool:
        client.put("/api/settings", json={"profile_url": "https://soundcloud.com/test"})
        run = client.post("/api/sync").json()["id"]
        try:
            assert entered.wait(3)
            assert client.get("/api/status").json()["active_run_id"] == run
            assert client.get(f"/api/sync/{run + 1}/completion").json() == {"observed": False}
            pending = [pool.submit(client.get, f"/api/sync/{run}/completion") for _ in range(2)]
        finally:
            release.set()
        for request in pending:
            assert request.result(3).json() == {"observed": True, "finished": True}
        status = client.get("/api/status").json()
        assert status["active_run_id"] is None and status["error"] == "Listing failed"


def test_invalid_token_does_not_leak_or_block_the_library(tmp_path):
    class Invalid(FakeProvider):
        @classmethod
        def likes(cls, profile, token):
            raise ProviderError("Токен SoundCloud недействителен или истёк.")

    client = TestClient(create_app(tmp_path, Invalid))
    client.put(
        "/api/settings",
        json={"profile_url": "https://soundcloud.com/a", "oauth_token": "private-secret"},
    )
    client.post("/api/sync")
    wait(client)
    status = client.get("/api/status").json()
    history = client.get("/api/sync/history").json()
    assert status["error"] is None
    assert history["items"][0]["status"] == "failed"
    assert "private-secret" not in str(status) + str(history)


def test_missing_tracks_checked_only_after_complete_listing_and_files_preserved(tmp_path):
    class Changes(FakeProvider):
        fail = False
        attempts = []
        mode = "initial"
        probe_calls = []

        @classmethod
        def likes(cls, profile, token):
            if cls.mode == "initial":
                yield from (
                    dict(FakeProvider.entries[0], id=str(i), title=str(i)) for i in (101, 102, 103)
                )
            elif cls.mode == "broken":
                yield dict(FakeProvider.entries[0], id="101")
                raise RuntimeError("partial response")

        @classmethod
        def probe(cls, track, token):
            cls.probe_calls.append(track["id"])
            return {"101": "unliked", "102": "unavailable", "103": "unknown"}[track["id"]]

    client = TestClient(create_app(tmp_path, Changes))
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/a"})
    client.post("/api/sync")
    wait(client)
    assert {x["availability"] for x in client.get("/api/tracks").json()["items"]} == {"available"}
    Changes.mode = "broken"
    client.post("/api/sync")
    wait(client)
    assert Changes.probe_calls == []
    partial = client.get("/api/sync/history").json()["items"][0]
    assert partial["status"] == "failed"
    assert [(item["id"], item["status"]) for item in partial["tracks"]] == [("101", "existing")]
    Changes.mode = "empty"
    client.post("/api/sync")
    wait(client)
    items = {item["id"]: item for item in client.get("/api/tracks").json()["items"]}
    assert {key: value["availability"] for key, value in items.items()} == {
        "101": "unliked",
        "102": "unavailable",
        "103": "unknown",
    }
    assert all(item["downloaded"] for item in items.values())
    assert {x["status"] for x in client.get("/api/sync/history").json()["items"][0]["tracks"]} == {
        "unliked",
        "unavailable",
        "unknown",
    }
    assert client.get("/api/audio/102").status_code == 200


def test_legacy_playlist_like_is_hidden_without_deleting_audio(tmp_path):
    client = TestClient(create_app(tmp_path, FakeProvider))
    (tmp_path / "audio" / "123.mp3").write_bytes(b"kept")
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        con.execute(
            """INSERT INTO tracks (id,title,artist,permalink_url,audio_file,added_at)
                       VALUES (?,?,?,?,?,?)""",
            (
                "123",
                "Playlist",
                "Artist",
                "https://soundcloud.com/a/sets/b",
                "123.mp3",
                "2026-01-01",
            ),
        )
    assert client.get("/api/tracks").json()["total"] == 0
    assert client.get("/api/status").json()["downloaded_tracks"] == 0
    assert (tmp_path / "audio" / "123.mp3").read_bytes() == b"kept"


def test_profile_update_waits_for_active_sync(tmp_path):
    entered, finish = Event(), Event()

    class BlockedProvider(FakeProvider):
        @classmethod
        def likes(cls, profile, token):
            entered.set()
            assert finish.wait(5)
            return iter(())

    client = TestClient(create_app(tmp_path, BlockedProvider))
    assert (
        client.put("/api/settings", json={"profile_url": "https://soundcloud.com/a"}).status_code
        == 200
    )
    assert client.post("/api/sync").status_code == 200
    try:
        assert entered.wait(2)
        assert (
            client.put(
                "/api/settings", json={"profile_url": "https://soundcloud.com/b"}
            ).status_code
            == 409
        )
    finally:
        finish.set()
    wait(client)
    assert (
        client.put("/api/settings", json={"profile_url": "https://soundcloud.com/b"}).status_code
        == 200
    )
