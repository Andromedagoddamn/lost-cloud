from urllib.parse import parse_qs, urlsplit

from fastapi.testclient import TestClient

from backend.app import create_app
from backend.routes import discovery, soundcloud
from backend.storage import Archive


def track(n):
    return {
        "id": n,
        "kind": "track",
        "title": f"Track {n}",
        "user": {"username": "User"},
        "duration": 12000,
        "permalink_url": f"https://soundcloud.com/user/t{n}",
    }


def test_mixes_are_unique_cached_and_playable(tmp_path, monkeypatch):
    client = TestClient(create_app(tmp_path))
    archive = Archive(tmp_path)
    assert client.get("/api/discovery/mixes").json() == {"items": []}
    with archive.connect() as con:
        for i in [1, 2]:
            con.execute(
                "INSERT INTO tracks (id,artist,title,added_at,permalink_url) VALUES(?,?,?,?,?)",
                (str(i), f"Artist{i}", "Title", "2026", track(i)["permalink_url"]),
            )
    calls = []

    def fake(path, **params):
        calls.append(path)
        n = int(path.split(":")[-1].split("/")[0])
        return {
            "collection": [
                track(1),
                track(3),
                track(3),
                track(n + 4),
                dict(track(7), sharing="private"),
                dict(track(8), policy="BLOCK"),
                dict(track(9), permalink_url="https://invalid.com/t"),
            ]
        }

    monkeypatch.setattr(discovery, "fetch", fake)
    groups = client.get("/api/discovery/mixes").json()["items"]
    assert len(groups) == 2
    assert sorted(t["id"] for g in groups for t in g["tracks"]) == ["3", "5", "6"]
    assert client.get("/api/discovery/mixes").json()["items"] == groups
    assert len(calls) == 2
    with archive.connect() as con:
        assert con.execute("SELECT COUNT(*) FROM tracks").fetchone()[0] == 2
        assert con.execute("SELECT duration FROM artist_tracks WHERE id='5'").fetchone()[0] == 12
    assert not list(archive.audio.iterdir())


def test_public_playlist_and_profile(tmp_path, monkeypatch):
    client = TestClient(create_app(tmp_path))
    client.put("/api/settings", json={"profile_url": "https://soundcloud.com/user"})

    def fake(path, **params):
        if path == "tracks":
            assert params["ids"] == "2"
            return [track(2)]
        if params["url"].endswith("/user"):
            return {"kind": "user", "username": "Demo", "avatar_url": "https://evil.example/1"}
        return {"kind": "playlist", "tracks": [track(1), {"id": 2}, track(1)]}

    monkeypatch.setattr(discovery, "fetch", fake)
    assert client.get("/api/discovery/profile").json() == {
        "name": "Demo",
        "url": "https://soundcloud.com/user",
        "avatar": None,
    }
    path = "/api/discovery/open"
    assert client.get(path, params={"url": "https://evil.example/user/t"}).status_code == 400
    result = client.get(path, params={"url": "https://soundcloud.com/user/sets/test?origin=share"})
    assert [t["id"] for t in result.json()["items"]] == ["1", "2"]


def test_ios_authorization_returns_only_result(tmp_path, monkeypatch):
    monkeypatch.setenv("LOSTCLOUD_SC_CLIENT_ID", "test")
    monkeypatch.setenv("LOSTCLOUD_SC_CLIENT_SECRET", "test")
    monkeypatch.setenv("LOSTCLOUD_SC_REDIRECT_URI", "https://testserver/api/soundcloud/callback")
    monkeypatch.delenv("LOSTCLOUD_SC_DESKTOP", raising=False)

    def respond(method, url, **kw):
        if method == "POST":
            return {"access_token": "sensitive", "refresh_token": "hidden", "expires_in": 300}
        return {"permalink_url": "https://soundcloud.com/demo"}

    monkeypatch.setattr(soundcloud, "request_json", respond)
    client = TestClient(create_app(tmp_path), base_url="https://testserver", follow_redirects=False)
    for code, expected in [("", "cancelled"), ("code", "complete")]:
        result = client.get("/api/soundcloud/connect?ios=1")
        state = parse_qs(urlsplit(result.headers["location"]).query)["state"][0]
        callback = client.get(soundcloud.CALLBACK, params={"code": code, "state": state})
        assert callback.headers["location"] == "lostcloud-auth://soundcloud/" + expected
        assert (
            client.get(soundcloud.CALLBACK, params={"code": code, "state": state}).status_code
            == 400
        )
    assert client.get("/api/status").json()["soundcloud_auth"] == "connected"


def test_short_link_only_accepts_public_soundcloud_destinations(monkeypatch):
    import pytest
    from fastapi import HTTPException

    class Redirect:
        headers = {"Location": "https://www.soundcloud.com/artist/track?utm_source=share"}

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            pass

    def redirect(url, **options):
        assert url == "https://on.soundcloud.com/abcd"
        assert not options["allow_redirects"]
        return Redirect()

    monkeypatch.setattr(discovery.provider.HTTP, "get", redirect)
    assert (
        discovery.public_url("https://on.soundcloud.com/abcd")
        == "https://soundcloud.com/artist/track"
    )
    Redirect.headers["Location"] = "https://example.com/artist/track"
    with pytest.raises(HTTPException):
        discovery.public_url("https://on.soundcloud.com/abcd")


def test_public_metadata_fallback_keeps_only_matching_and_complete_items(tmp_path, monkeypatch):
    import json
    from types import SimpleNamespace

    client = TestClient(create_app(tmp_path))
    profile_url = "https://soundcloud.com/user"
    playlist_url = profile_url + "/sets/demo"
    client.put("/api/settings", json={"profile_url": profile_url})

    def unavailable(*a, **kw):
        raise ValueError("unavailable")

    def page(url, **kwargs):
        assert url in {profile_url, playlist_url}
        assert kwargs["allow_redirects"] is False
        profile = {"kind": "user", "username": "Demo", "permalink_url": profile_url}
        playlist = {
            "kind": "playlist",
            "permalink_url": playlist_url,
            "tracks": [track(1), {"id": 2}],
        }
        body = json.dumps([{"data": profile}, {"data": playlist}])
        return SimpleNamespace(status_code=200, text=f"window.__sc_hydration = {body};</script>")

    monkeypatch.setattr(discovery, "fetch", unavailable)
    monkeypatch.setattr(discovery.provider.HTTP, "get", page)
    assert client.get("/api/discovery/profile").json()["name"] == "Demo"
    result = client.get("/api/discovery/open", params={"url": playlist_url})
    assert [row["id"] for row in result.json()["items"]] == ["1"]


def test_mixes_recover_independently_and_retain_last_good_station(tmp_path, monkeypatch):
    from types import SimpleNamespace

    client = TestClient(create_app(tmp_path))
    with Archive(tmp_path).connect() as con:
        for i in [1, 2]:
            con.execute(
                "INSERT INTO tracks (id, artist, title, added_at, permalink_url) VALUES(?,?,?,?,?)",
                (str(i), f"Artist{i}", "Title", "2026", track(i)["permalink_url"]),
            )
    now = 0
    calls = []

    def station(ident):
        calls.append(ident)
        if now > 900 or (ident == "2" and now < 60):
            return []
        return [discovery.normalize(track(int(ident) + 10))]

    monkeypatch.setattr(discovery, "time", SimpleNamespace(monotonic=lambda: now))
    monkeypatch.setattr(discovery, "station", station)
    path = "/api/discovery/mixes"
    assert len(client.get(path).json()["items"]) == 1
    now = 61
    result = client.get(path).json()["items"]
    assert len(result) == 2
    assert calls.count("1") == 1 and calls.count("2") == 2
    now = 1000
    assert client.get(path).json()["items"] == result
    assert len(calls) == 5


def test_known_tracks_only_probes_station_candidates(tmp_path, monkeypatch):
    from contextlib import contextmanager

    archive = Archive(tmp_path)
    connect = archive.connect
    with connect() as con:
        con.executemany(
            """INSERT INTO tracks (id,title,artist,added_at,permalink_url)
               VALUES (?, 'Title', 'Artist', '2026', 'url')""",
            [(str(i),) for i in range(1000)],
        )
        con.executemany(
            "INSERT INTO deleted_tracks VALUES (?, '2026')",
            [(str(i),) for i in range(1000, 2000)],
        )

    @contextmanager
    def bounded_query():
        with connect() as con:
            # Abort a table scan. A few indexed lookups take far fewer VM steps.
            con.set_progress_handler(lambda: 1, 1000)
            yield con

    monkeypatch.setattr(archive, "connect", bounded_query)
    groups = [[{"id": "1"}, {"id": "1001"}], [{"id": "1"}, {"id": "2001"}]]
    assert discovery.known_tracks(archive, groups) == {"1", "1001"}
    assert discovery.known_tracks(archive, []) == set()


def test_overlapping_mixes_share_refresh_without_blocking_other_seeds(tmp_path, monkeypatch):
    from concurrent.futures import Future, ThreadPoolExecutor
    from threading import Event

    started = Event()
    waiting = Event()
    release = Event()
    calls = []
    ids = ["1"]

    class ObservedFuture(Future):
        def result(self, *args, **kwargs):
            waiting.set()
            return super().result(*args, **kwargs)

    def seeds(archive):
        return [{"id": key, "artist": key, "title": key} for key in ids]

    def station(key):
        calls.append(key)
        if key == "1":
            started.set()
            assert release.wait(5)
        return [discovery.normalize(track(int(key) + 10))]

    monkeypatch.setattr(discovery, "Future", ObservedFuture)
    monkeypatch.setattr(discovery, "seeds", seeds)
    monkeypatch.setattr(discovery, "station", station)
    path = "/api/discovery/mixes"
    with TestClient(create_app(tmp_path)) as client, ThreadPoolExecutor(max_workers=3) as pool:
        first = pool.submit(client.get, path)
        try:
            assert started.wait(3)
            ids = ["1", "2"]
            overlap = pool.submit(client.get, path)
            assert waiting.wait(3)
            ids = ["2"]
            fast = pool.submit(client.get, path).result(timeout=3).json()["items"]
            assert [item["seed"] for item in fast] == ["2"]
        finally:
            release.set()
        slow = first.result(timeout=3).json()["items"]
        assert [item["seed"] for item in slow] == ["1"]
        assert overlap.result(timeout=3).json()["items"] == slow + fast
    assert calls == ["1", "2"]


def test_profile_cache_expires_and_follows_settings(tmp_path, monkeypatch):
    from types import SimpleNamespace

    now = 0
    calls = []

    def resolve(url):
        calls.append(url)
        return {"kind": "user", "username": f"User {len(calls)}"}

    monkeypatch.setattr(discovery, "time", SimpleNamespace(monotonic=lambda: now))
    monkeypatch.setattr(discovery, "resolve", resolve)
    path = "/api/discovery/profile"
    first, second = "https://soundcloud.com/first", "https://soundcloud.com/second"
    with TestClient(create_app(tmp_path)) as client:
        client.put("/api/settings", json={"profile_url": first})
        assert client.get(path).json()["name"] == "User 1"
        now = 299
        assert client.get(path).json()["name"] == "User 1"
        now = 301
        assert client.get(path).json()["name"] == "User 2"
        client.put("/api/settings", json={"profile_url": second})
        assert client.get(path).json() == {"url": second, "name": "User 3", "avatar": None}
        assert calls == [first, first, second]
        with Archive(tmp_path).connect() as con:
            con.execute("DELETE FROM settings WHERE key='profile_url'")
        assert client.get(path).status_code == 404
