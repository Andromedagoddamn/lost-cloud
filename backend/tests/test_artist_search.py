from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event
from unittest.mock import Mock

import pytest
from fastapi.testclient import TestClient

from backend import provider
from backend.app import create_app


class ArtistSearchProvider:
    search_calls = []
    artist_id_calls = []
    artist_track_calls = []

    @classmethod
    def reset(cls):
        cls.search_calls = []
        cls.artist_id_calls = []
        cls.artist_track_calls = []

    @classmethod
    def search_artists(cls, q, offset, limit):
        cls.search_calls.append((q, offset, limit))
        items = [
            {
                "id": "77",
                "name": "Twin Name",
                "avatar_url": "https://i1.sndcdn.com/avatar-77.jpg",
                "permalink_url": "https://soundcloud.com/twin-one",
                "track_count": 12,
                "followers_count": 500,
            },
            {
                "id": "88",
                "name": "Twin Name",
                "avatar_url": None,
                "permalink_url": "https://soundcloud.com/twin-two",
                "track_count": 3,
                "followers_count": 20,
            },
        ]
        return items[offset : offset + limit], offset == 0

    @classmethod
    def artist_tracks_by_id(cls, artist_id, token):
        assert token is None
        cls.artist_id_calls.append(artist_id)
        return (
            {
                "id": str(artist_id),
                "name": "Twin Name",
                "avatar_url": "https://i1.sndcdn.com/avatar-77.jpg",
                "permalink_url": "https://soundcloud.com/twin-one",
            },
            [
                {
                    "id": "201",
                    "title": "Latest Track",
                    "artist": "Twin Name",
                    "duration": 180.0,
                    "artwork_url": "https://i1.sndcdn.com/track-201.jpg",
                    "permalink_url": "https://soundcloud.com/twin-one/latest",
                    "released_at": 200,
                },
                {
                    "id": "200",
                    "title": "Older Track",
                    "artist": "Twin Name",
                    "duration": 120.0,
                    "artwork_url": None,
                    "permalink_url": "https://soundcloud.com/twin-one/older",
                    "released_at": 100,
                },
            ],
        )

    @classmethod
    def artist_tracks(cls, url, token):
        cls.artist_track_calls.append(url)
        return cls.artist_tracks_by_id("77", token)

    @staticmethod
    def download(track, token, directory):
        name = track["id"] + ".mp3"
        (Path(directory) / name).write_bytes(b"audio-bytes")
        return name, {}


def test_artist_search_endpoint_and_pagination(tmp_path):
    ArtistSearchProvider.reset()
    client = TestClient(create_app(tmp_path, ArtistSearchProvider))

    first = client.get("/api/search/artists", params={"q": "  twin  ", "limit": 1})
    assert first.status_code == 200
    body = first.json()
    assert ArtistSearchProvider.search_calls == [("twin", 0, 1)]
    assert body["next_offset"] == 1
    assert len(body["items"]) == 1
    assert body["items"][0]["id"] == "77"
    assert body["items"][0]["track_count"] == 12
    assert body["items"][0]["followers_count"] == 500

    second = client.get("/api/search/artists", params={"q": "twin", "offset": 1, "limit": 1})
    assert second.status_code == 200
    assert second.json()["next_offset"] is None
    assert second.json()["items"][0]["id"] == "88"


def test_artist_search_validation_safe_errors_and_unsupported_provider(tmp_path):
    client = TestClient(create_app(tmp_path, ArtistSearchProvider))
    for params in ({}, {"q": "   "}, {"q": "x", "limit": 201}, {"q": "x", "offset": -1}):
        assert client.get("/api/search/artists", params=params).status_code == 422

    class BrokenProvider:
        @staticmethod
        def search_artists(*args):
            raise RuntimeError("secret-artist-token")

        @staticmethod
        def artist_tracks_by_id(*args):
            raise RuntimeError("secret-profile-token")

    broken = TestClient(create_app(tmp_path / "broken", BrokenProvider))
    search_resp = broken.get("/api/search/artists?q=test")
    assert search_resp.status_code == 502
    assert "secret-artist-token" not in search_resp.text

    profile_resp = broken.get("/api/artists/77/tracks")
    assert profile_resp.status_code == 502
    assert "secret-profile-token" not in profile_resp.text

    class LegacyProvider:
        pass

    legacy = TestClient(create_app(tmp_path / "legacy", LegacyProvider))
    assert legacy.get("/api/search/artists?q=test").status_code == 501
    assert legacy.get("/api/artists/77/tracks").status_code == 501


def test_artist_tracks_by_id_registers_playable_savable_tracks_and_shares_cache(tmp_path):
    ArtistSearchProvider.reset()
    client = TestClient(create_app(tmp_path, ArtistSearchProvider))

    assert client.get("/api/artists/not-a-number/tracks").status_code == 404

    page1 = client.get("/api/artists/77/tracks?limit=1")
    assert page1.status_code == 200
    data1 = page1.json()
    assert data1["artist"]["id"] == "77"
    assert data1["total"] == 2
    assert data1["next_offset"] == 1
    assert data1["items"][0]["id"] == "201"
    assert data1["items"][0]["in_library"] is False
    assert data1["items"][0]["artwork_url"] == "/api/artwork/201"

    # Tracks returned by artist_id are playable and can be saved into the local archive.
    assert client.get("/api/audio/201").content == b"audio-bytes"
    assert client.put("/api/library/tracks/201").json() == {"in_library": True}

    # Re-reading by track ID reuses the cached artist profile while returning live in_library flags.
    by_track = client.get("/api/artists/by-track/201")
    assert by_track.status_code == 200
    by_track_data = by_track.json()
    assert by_track_data["items"][0]["id"] == "201"
    assert by_track_data["items"][0]["in_library"] is True
    assert by_track_data["items"][1]["in_library"] is False
    assert ArtistSearchProvider.artist_id_calls == ["77"]
    assert ArtistSearchProvider.artist_track_calls == []

    # Second page served from cache without calling provider again.
    page2 = client.get("/api/artists/77/tracks?offset=1&limit=1")
    assert page2.status_code == 200
    assert page2.json()["next_offset"] is None
    assert page2.json()["items"][0]["id"] == "200"
    assert ArtistSearchProvider.artist_id_calls == ["77"]


def test_slow_artist_by_id_does_not_block_another_artist(tmp_path):
    started = Event()
    release = Event()

    class SlowArtistProvider:
        @staticmethod
        def artist_tracks_by_id(artist_id, token):
            if artist_id == "100":
                started.set()
                assert release.wait(5)
            return {"id": artist_id, "name": f"Artist {artist_id}"}, []

    client = TestClient(create_app(tmp_path, SlowArtistProvider))
    with ThreadPoolExecutor(max_workers=2) as pool:
        slow = pool.submit(client.get, "/api/artists/100/tracks")
        try:
            assert started.wait(3)
            fast = pool.submit(client.get, "/api/artists/200/tracks")
            assert fast.result(timeout=3).status_code == 200
        finally:
            release.set()
        assert slow.result(timeout=3).status_code == 200


def test_provider_normalizes_artist_search_and_artist_tracks_by_id(monkeypatch):
    class IE:
        _API_V2_BASE = "https://api-v2.soundcloud.com/"

        def __init__(self, ydl):
            pass

        def initialize(self):
            pass

        def _call_api(self, url, ident, query=None, headers=None):
            if url.endswith("/search/users"):
                assert query["q"] == "artist"
                assert query["offset"] == 2
                return {
                    "collection": [
                        {
                            "id": 91,
                            "username": "Valid Artist",
                            "avatar_url": "https://i1.sndcdn.com/avatars-91.jpg",
                            "permalink_url": "https://soundcloud.com/valid-artist",
                            "track_count": 7,
                            "followers_count": 1024,
                        },
                        {
                            "id": 92,
                            "username": "Bad Avatar",
                            "avatar_url": "https://evil.example/a.jpg",
                            "permalink_url": "https://www.soundcloud.com/bad-avatar",
                            "track_count": -1,
                            "followers_count": True,
                        },
                        {
                            "id": 93,
                            "username": "Evil Link",
                            "permalink_url": "https://evil.example/user",
                        },
                    ],
                    "next_href": "https://api-v2.soundcloud.com/search/users?offset=12",
                }
            if url.endswith("/users/91"):
                return {
                    "id": 91,
                    "username": "Valid Artist",
                    "avatar_url": "https://i1.sndcdn.com/avatars-91.jpg",
                    "permalink_url": "https://soundcloud.com/valid-artist",
                }
            if url.endswith("/users/91/tracks"):
                return {
                    "collection": [
                        {
                            "id": 10,
                            "title": "Old",
                            "duration": 60000,
                            "permalink_url": "https://soundcloud.com/valid-artist/old",
                            "created_at": "2024-01-01T00:00:00Z",
                        },
                        {
                            "id": 11,
                            "title": "New",
                            "duration": 90000,
                            "artwork_url": "https://i1.sndcdn.com/art-11.jpg",
                            "permalink_url": "https://soundcloud.com/valid-artist/new",
                            "created_at": "2025-01-01T00:00:00Z",
                        },
                        {
                            "id": 12,
                            "title": "Evil",
                            "permalink_url": "https://evil.example/track",
                        },
                    ],
                    "next_href": None,
                }
            raise AssertionError(f"Unexpected URL: {url}")

    monkeypatch.setattr(provider, "public_api", lambda *a, **kw: Mock(status_code=401))
    monkeypatch.setattr(provider, "SoundcloudUserIE", IE)

    artists, has_next = provider.search_artists("artist", 2, 10)
    assert has_next is True
    assert len(artists) == 2
    assert artists[0] == {
        "id": "91",
        "name": "Valid Artist",
        "avatar_url": "https://i1.sndcdn.com/avatars-91.jpg",
        "permalink_url": "https://soundcloud.com/valid-artist",
        "track_count": 7,
        "followers_count": 1024,
    }
    assert artists[1]["id"] == "92"
    assert artists[1]["avatar_url"] is None
    assert artists[1]["track_count"] is None
    assert artists[1]["followers_count"] is None

    profile, tracks = provider.artist_tracks_by_id("91", None)
    assert profile["id"] == "91"
    assert profile["name"] == "Valid Artist"
    assert [t["id"] for t in tracks] == ["11", "10"]
    assert tracks[0]["duration"] == 90.0
    assert tracks[1]["artwork_url"] == "https://i1.sndcdn.com/avatars-91.jpg"

    with pytest.raises(provider.ProviderError):
        provider.artist_tracks_by_id("abc", None)
