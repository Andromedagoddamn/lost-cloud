from unittest.mock import MagicMock, Mock

import pytest
import requests

from backend import provider
from backend.routes import discovery, soundcloud
from backend.storage import Archive
from backend.sync import SyncService


def test_search_discovery_and_oauth_share_pool_without_sharing_auth(monkeypatch):
    adapter = provider.HTTP.get_adapter(provider.API_V2)
    assert (adapter._pool_connections, adapter._pool_maxsize) == (16, 32)
    response = Mock(status_code=200)
    response.json.return_value = {
        "collection": [{"id": 8, "permalink_url": "https://soundcloud.com/a/b"}]
    }
    request = Mock(return_value=response)
    monkeypatch.setattr(provider.HTTP, "request", request)
    soundcloud.request_json(
        "GET", "https://api.soundcloud.com/me", headers={"Authorization": "OAuth private"}
    )
    discovery.resolve("https://soundcloud.com/a/b")
    tracks, more = provider.search_tracks("a", 3, 10)
    assert not more and tracks[0]["id"] == "8"
    oauth, resolve, search = request.call_args_list
    assert oauth.kwargs["headers"]["Authorization"] == "OAuth private"
    assert resolve.args[1] == provider.API_V2 + "resolve"
    assert search.args[1] == provider.API_V2 + "search/tracks"
    assert search.kwargs["params"] == {
        "client_id": provider.WEB_CLIENT_ID,
        "q": "a",
        "limit": 10,
        "offset": 3,
        "linked_partitioning": "1",
    }
    for call in (resolve, search):
        assert "Authorization" not in call.kwargs["headers"]
        assert call.kwargs["timeout"] and call.kwargs["allow_redirects"] is False


def test_probe_batches_fifty_and_rejects_ambiguous_results(monkeypatch):
    chunks = []

    def tracks(url, **kwargs):
        assert url == provider.API_V2 + "tracks"
        assert not kwargs["allow_redirects"] and kwargs["timeout"]
        ids = kwargs["params"]["ids"].split(",")
        chunks.append(ids)
        rows = [{"id": int(i)} for i in ids[3:]]
        rows.extend(
            [{"id": ids[0], "sharing": "private"}, {"id": ids[1], "policy": "BLOCK"}, {"id": 999}]
        )
        return Mock(status_code=200, json=lambda: rows)

    monkeypatch.setattr(provider.HTTP, "get", tracks)
    found = provider.probe_batch(range(105))
    assert [len(chunk) for chunk in chunks] == [50, 50, 5]
    assert found == {ident: "unliked" for chunk in chunks for ident in chunk[3:]}


@pytest.mark.parametrize("failure", [401, 403, 429, "network", "partial"])
def test_sync_falls_back_to_permalinks_for_unconfirmed_results(tmp_path, monkeypatch, failure):
    archive = Archive(tmp_path)
    with archive.connect() as con:
        con.execute("INSERT INTO runs (started_at,status) VALUES ('now','running')")
        con.executemany(
            """INSERT INTO tracks (id,title,artist,permalink_url,added_at,local_only)
               VALUES (?, 'Title', 'Artist', 'https://soundcloud.com/a/t', 'now', ?)""",
            [("1", 0), ("2", 0), ("3", 1)],
        )
    probe = Mock(return_value="unknown")
    get = Mock()
    if failure == "network":
        get.side_effect = requests.Timeout()
    elif failure == "partial":
        get.return_value = Mock(status_code=200, json=lambda: [{"id": 2}])
    else:
        get.return_value = Mock(status_code=failure)
    monkeypatch.setattr(provider.HTTP, "get", get)
    monkeypatch.setattr(provider, "probe", probe)
    SyncService(archive, provider).finish(1, set(), [], [], None)
    assert get.call_count == 1 and get.call_args.kwargs["params"]["ids"] == "1,2"
    assert {call.args[0]["id"] for call in probe.call_args_list} == (
        {"1"} if failure == "partial" else {"1", "2"}
    )
    with archive.connect() as con:
        assert con.execute("SELECT status FROM runs").fetchone()[0] == "completed"
        assert list(
            map(tuple, con.execute("SELECT track_id,status FROM run_tracks ORDER BY rowid"))
        ) == [("1", "unknown"), ("2", "unliked" if failure == "partial" else "unknown")]


@pytest.mark.parametrize("complete", [False, True])
def test_artist_uses_complete_resolved_profile(monkeypatch, complete):
    user = {
        "id": 1,
        "username": "Artist",
        "avatar_url": None,
        "permalink_url": "https://soundcloud.com/a",
    }
    urls = []

    def api(url, *args, **kwargs):
        urls.append(url)
        if url == "resolve":
            return {"user": user if complete else {"id": 1}}
        if url.endswith("/tracks"):
            return {"collection": []}
        return user

    extractor = Mock(_API_V2_BASE=provider.API_V2, _call_api=api)
    extractor._resolv_url.return_value = "resolve"
    monkeypatch.setattr(provider, "YoutubeDL", MagicMock())
    monkeypatch.setattr(provider, "SoundcloudUserIE", Mock(return_value=extractor))
    profile, items = provider.artist_tracks("https://soundcloud.com/a/b", None)
    assert not items and profile["name"] == "Artist"
    assert urls.count(provider.API_V2 + "users/1") == (0 if complete else 1)
    assert urls[-1] == provider.API_V2 + "users/1/tracks"


def test_artwork_rejects_redirects_credentials_and_oversized_streams(monkeypatch, tmp_path):
    get = MagicMock()
    monkeypatch.setattr(provider.HTTP, "get", get)
    for url in ("https://user@i.sndcdn.com/t", "https://example.com/t", "http://sndcdn.com/t"):
        assert provider.artwork(url, "1", tmp_path) is None
    get.assert_not_called()
    response = get.return_value.__enter__.return_value
    response.headers = {"Content-Type": "image/png", "Location": "https://example.com/t"}
    response.status_code = 302
    assert provider.artwork("https://i.sndcdn.com/t", "1", tmp_path) is None
    assert get.call_args.kwargs["allow_redirects"] is False
    response.iter_content.assert_not_called()
    response.status_code = 200
    response.iter_content.return_value = [b"a" * (5 * 1024 * 1024), b"b"]
    assert provider.artwork("https://i.sndcdn.com/t", "1", tmp_path) is None
    assert not list(tmp_path.iterdir())
