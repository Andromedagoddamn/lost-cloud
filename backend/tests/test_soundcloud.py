from concurrent.futures import Future, ThreadPoolExecutor
from threading import Barrier, Event
from urllib.parse import parse_qs, urlsplit

import pytest
from fastapi import HTTPException
from fastapi.testclient import TestClient

from backend.app import create_app
from backend.routes import soundcloud as sc

HEAD = {"X-LostCloud": "1"}
LIBRARY = "/api/soundcloud/library"


@pytest.fixture
def connected(tmp_path, monkeypatch):
    for key, value in [
        ("CLIENT_ID", "client"),
        ("CLIENT_SECRET", "hidden"),
        ("REDIRECT_URI", "https://testserver/api/soundcloud/callback"),
    ]:
        monkeypatch.setenv("LOSTCLOUD_SC_" + key, value)
    calls = []

    def fake(method, url, **kwargs):
        calls.append((url, kwargs))
        if method == "POST":
            return {"access_token": "sensitive", "refresh_token": "rotated", "expires_in": 3600}
        assert kwargs["headers"]["Authorization"] == "OAuth sensitive"
        if url.endswith("/me"):
            return {"username": "Demo", "permalink_url": "https://soundcloud.com/demo"}
        if "/me/likes/system-playlists" in url:
            return {
                "collection": [
                    {
                        "title": "Radio",
                        "permalink_url": "https://soundcloud.com/discover/sets/track-stations:42",
                    }
                ]
            }
        return {
            "collection": [
                {"id": 42, "title": "Track", "permalink_url": "https://soundcloud.com/demo/t"},
                {"permalink_url": "https://example.com/evil"},
            ]
        }

    monkeypatch.setattr(sc, "request_json", fake)
    with TestClient(create_app(tmp_path), base_url="https://testserver") as client:
        assert client.get("/api/status").json()["soundcloud_auth"] == "public_only"
        r = client.get("/api/soundcloud/connect", follow_redirects=False)
        params = parse_qs(urlsplit(r.headers["location"]).query)
        assert params["code_challenge_method"] == ["S256"]
        assert "hidden" not in r.headers["location"]
        assert client.get(sc.CALLBACK + "?state=bad&code=x").status_code == 400
        callback = sc.CALLBACK + "?state=" + params["state"][0] + "&code=ok"
        assert client.get(callback).status_code == 200
        assert client.get(callback).status_code == 400
        yield client, calls


def test_account(connected):
    client, calls = connected
    status = client.get("/api/status").json()
    assert status["soundcloud_auth"] == "connected"
    assert status["profile_url"] == "https://soundcloud.com/demo"
    assert "sensitive" not in str(status) and "rotated" not in str(status)
    route = "/api/soundcloud/library"
    r = client.get(route)
    assert r.headers["cache-control"] == "no-store"
    assert len(r.json()["items"]) == 6 and "evil" not in r.text
    assert "track-stations:42" in r.text
    count = len(calls)
    assert client.get(route).json() == r.json() and len(calls) == count
    assert client.post("/api/soundcloud/refresh-session", headers=HEAD).is_success
    assert calls[-2][1]["data"]["refresh_token"] == "rotated"
    assert client.post("/api/soundcloud/disconnect").status_code == 403
    assert client.post("/api/soundcloud/disconnect", headers=HEAD).is_success
    assert client.get(route).status_code == 401
    assert client.get("/api/status").json()["soundcloud_auth"] == "public_only"


def test_rejected_refresh(connected, monkeypatch):
    client, _ = connected
    attempts = []

    def reject(method, url, **kwargs):
        attempts.append(method)
        raise HTTPException(401, sc.RECONNECT)

    monkeypatch.setattr(sc, "request_json", reject)
    assert client.get("/api/soundcloud/library").status_code == 401
    assert attempts == ["GET"] * 5 + ["POST"]
    assert client.get("/api/status").json()["soundcloud_auth"] == "expired"
    assert client.get("/api/recommendations").json() == {"items": []}


def test_unconfigured(tmp_path, monkeypatch):
    monkeypatch.delenv("LOSTCLOUD_SC_CLIENT_ID", raising=False)
    client = TestClient(create_app(tmp_path))
    assert client.get("/api/soundcloud/connect").status_code == 503
    assert client.get("/api/status").json()["soundcloud_configured"] is False


def test_automatic_rotation_and_retry(connected, monkeypatch):
    client, calls = connected
    original = sc.request_json
    rejected = False

    def once(method, url, **kwargs):
        nonlocal rejected
        if not rejected:
            rejected = True
            raise HTTPException(401, sc.RECONNECT)
        return original(method, url, **kwargs)

    monkeypatch.setattr(sc, "request_json", once)
    assert client.get("/api/soundcloud/library").is_success
    assert [kw["data"]["grant_type"] for url, kw in calls if url.endswith("/token")] == [
        "authorization_code",
        "refresh_token",
    ]
    assert client.get("/api/status").json()["soundcloud_auth"] == "connected"


def test_desktop_without_client_keys(tmp_path, monkeypatch):
    import json
    import time

    monkeypatch.delenv("LOSTCLOUD_SC_CLIENT_ID", raising=False)
    monkeypatch.setenv("LOSTCLOUD_SC_DESKTOP", str(tmp_path))
    with TestClient(create_app(tmp_path)) as client:
        assert client.get("/api/status").json()["soundcloud_auth"] == "public_only"
        assert client.get("/api/soundcloud/connect").is_success
        assert client.get("/api/soundcloud/library").status_code == 401
        path = tmp_path / "library.json"
        entry = {"title": "Station", "url": "https://soundcloud.com/discover/sets/station:7"}
        data = {
            "updated": time.time() * 1000,
            "generation": "",
            "state": "connected",
            "items": [
                {"title": "Radio", "entries": [entry, dict(entry, url="https://evil.example/")]}
            ],
        }
        path.write_text(json.dumps(data))
        assert client.get("/api/status").json()["soundcloud_auth"] == "connected"
        assert client.get("/api/soundcloud/library").json()["items"][0]["entries"] == [entry]
        assert client.post("/api/soundcloud/refresh-session", headers=HEAD).is_success
        assert client.get("/api/status").json()["soundcloud_auth"] == "connected"
        data["updated"] = 0
        path.write_text(json.dumps(data))
        assert client.get("/api/status").json()["soundcloud_auth"] == "expired"
        assert client.post("/api/soundcloud/disconnect", headers=HEAD).is_success
        assert not path.exists()
        assert client.get("/api/status").json()["soundcloud_auth"] == "public_only"


def test_library_parallel_fetch_is_shared_by_concurrent_callers(connected, monkeypatch):
    client, _ = connected
    waiting = Event()
    workers = Barrier(5, timeout=5)
    urls = []

    class ObservedFuture(Future):
        def result(self, timeout=None):
            waiting.set()
            return super().result(timeout=5)

    def fetch(method, url, **kwargs):
        assert method == "GET"
        urls.append(url)
        workers.wait()
        assert waiting.wait(5)
        return [{"permalink_url": "https://soundcloud.com/demo/item"}]

    monkeypatch.setattr(sc, "Future", ObservedFuture)
    monkeypatch.setattr(sc, "request_json", fetch)
    with ThreadPoolExecutor(2) as pool:
        calls = [pool.submit(client.get, LIBRARY) for _ in range(2)]
        results = [call.result(10).json() for call in calls]
    assert results[0] == results[1]
    assert [item["title"] for item in results[0]["items"]] == list(sc.LIBRARY_PATHS.values())
    assert len(set(urls)) == len(urls) == 5


@pytest.mark.parametrize("reject_again", [False, True])
def test_library_rotates_once_for_multiple_401s_and_retries_only_those(
    connected, monkeypatch, reject_again
):
    client, _ = connected
    requested, exchanges = [], []

    def fetch(method, url, **kwargs):
        if method == "POST":
            exchanges.append(kwargs["data"]["refresh_token"])
            return {"access_token": "new", "refresh_token": "next", "expires_in": 3600}
        token = kwargs["headers"]["Authorization"]
        requested.append((url, token))
        if "/likes/" in url and (reject_again or token == "OAuth sensitive"):
            raise HTTPException(401, sc.RECONNECT)
        return []

    monkeypatch.setattr(sc, "request_json", fetch)
    response = client.get(LIBRARY)
    assert response.status_code == (401 if reject_again else 200)
    assert exchanges == ["rotated"]
    assert sum(token == "OAuth sensitive" for _, token in requested) == 5
    assert len(requested) == 8
    assert all("/likes/" in url for url, token in requested if token == "OAuth new")
    assert client.get("/api/status").json()["soundcloud_auth"] == (
        "expired" if reject_again else "connected"
    )


@pytest.mark.parametrize("unauthorized", [False, True])
def test_disconnect_retires_inflight_requests_without_refresh_or_cache(
    connected, monkeypatch, unauthorized
):
    client, _ = connected
    ready, release = Event(), Event()
    workers = Barrier(5, action=ready.set, timeout=5)

    def fetch(method, url, **kwargs):
        assert method == "GET"
        workers.wait()
        assert release.wait(5)
        if unauthorized:
            raise HTTPException(401, sc.RECONNECT)
        return [{"id": 42, "title": "Private", "permalink_url": "https://soundcloud.com/a/b"}]

    monkeypatch.setattr(sc, "request_json", fetch)
    with ThreadPoolExecutor(2) as pool:
        request = pool.submit(client.get, LIBRARY)
        try:
            assert ready.wait(5)
            disconnect = pool.submit(client.post, "/api/soundcloud/disconnect", headers=HEAD)
            assert disconnect.result(3).is_success
            assert client.get(LIBRARY).status_code == 401
        finally:
            release.set()
        response = request.result(5)
    assert response.status_code == 401 and "Private" not in response.text
    assert client.get(LIBRARY).status_code == 401
    assert client.get("/api/status").json()["soundcloud_auth"] == "public_only"


def test_library_partial_failure_keeps_successes_and_all_errors_are_retried(connected, monkeypatch):
    client, _ = connected
    recover = False

    def fetch(method, url, **kwargs):
        if recover and "/me/playlists?" in url:
            return {
                "collection": [{"title": "Saved", "permalink_url": "https://soundcloud.com/a/t"}]
            }
        if "/me/tracks?" in url:
            return {"collection": None}
        raise HTTPException(502, sc.UNAVAILABLE)

    monkeypatch.setattr(sc, "request_json", fetch)
    assert client.get(LIBRARY).status_code == 502
    recover = True
    assert client.get(LIBRARY).json()["items"] == [
        {
            "title": "Мои плейлисты",
            "entries": [{"title": "Saved", "url": "https://soundcloud.com/a/t"}],
        }
    ]
