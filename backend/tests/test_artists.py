import sqlite3
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from threading import Event

from fastapi.testclient import TestClient

from backend.app import create_app


class ArtistProvider:
    downloads = 0
    artwork_downloads = 0
    download_tokens = []

    @staticmethod
    def artist_tracks(url, token):
        assert token is None
        return {'id': '1', 'name': 'Artist', 'avatar_url': None, 'permalink_url': 'https://soundcloud.com/a'}, [
            {'id': '2', 'title': 'New', 'artist': 'Artist', 'duration': 10, 'artwork_url': 'https://i1.sndcdn.com/example.jpg', 'permalink_url': 'https://soundcloud.com/a/new', 'released_at': 2},
            {'id': '1', 'title': 'Old', 'artist': 'Artist', 'duration': 10, 'artwork_url': None, 'permalink_url': 'https://soundcloud.com/a/old', 'released_at': 1},
        ]

    @classmethod
    def download(cls, track, token, directory):
        cls.downloads += 1
        cls.download_tokens.append(token)
        name = track['id'] + '.mp3'
        (Path(directory) / name).write_bytes(b'0123456789')
        return name, {}

    @classmethod
    def artwork(cls, url, track_id, directory):
        cls.artwork_downloads += 1
        name = track_id + '.jpg'
        (Path(directory) / name).write_bytes(b'image')
        return name


def test_artist_tracks_play_and_like(tmp_path):
    ArtistProvider.downloads = 0
    ArtistProvider.artwork_downloads = 0
    ArtistProvider.download_tokens = []
    app = create_app(tmp_path, ArtistProvider)
    with sqlite3.connect(tmp_path / 'lostcloud.sqlite3') as con:
        con.execute("INSERT INTO tracks (id,title,artist,permalink_url,added_at) VALUES ('1','Old','Artist','https://soundcloud.com/a/old','2026')")
        con.execute("INSERT INTO settings VALUES ('oauth_token', 'secret')")
        con.execute("INSERT INTO settings VALUES ('datadome_cookie', 'session-cookie')")
    client = TestClient(app)
    first = client.get('/api/artists/by-track/1?limit=1').json()
    assert first['artist']['name'] == 'Artist'
    assert first['items'][0]['id'] == '2'
    assert first['items'][0]['artwork_url'] == '/api/artwork/2'
    assert client.get('/api/artwork/2').content == b'image'
    assert client.get('/api/artwork/2').content == b'image'
    assert ArtistProvider.artwork_downloads == 1
    assert first['next_offset'] == 1
    assert client.get('/api/artists/by-track/2?offset=1').json()['items'][0]['id'] == '1'
    # Visualisation and equalizer prewarming must never download an unplayed track.
    assert client.head('/api/audio/2?eq=1,0,0,0,0&warm=1').status_code == 404
    assert client.get('/api/levels/2').status_code == 404
    assert ArtistProvider.downloads == 0
    audio = client.get('/api/audio/2', headers={'Range': 'bytes=2-4'})
    assert audio.status_code == 206 and audio.content == b'234'
    assert client.get('/api/audio/2').content == b'0123456789'
    assert ArtistProvider.downloads == 1
    assert ArtistProvider.download_tokens == [None]
    assert client.post('/api/artists/tracks/2/like').json()['liked']
    assert ArtistProvider.download_tokens == [None, None]
    assert any(item['id'] == '2' for item in client.get('/api/tracks').json()['items'])
    assert client.get('/api/artists/by-track/1').json()['items'][0]['liked']


def test_profile_reused_across_its_tracks_but_library_flags_are_live(tmp_path):
    class Provider(ArtistProvider):
        calls = 0

        @classmethod
        def artist_tracks(cls, url, token):
            cls.calls += 1
            return super().artist_tracks(url, token)

    app = create_app(tmp_path, Provider)
    with sqlite3.connect(tmp_path / 'lostcloud.sqlite3') as con:
        con.execute("""INSERT INTO tracks (id,title,artist,permalink_url,added_at)
                       VALUES ('1','Old','Artist','https://soundcloud.com/a/old','2026')""")
    with TestClient(app) as client:
        assert client.get('/api/artists/by-track/1').json()['total'] == 2
        with sqlite3.connect(tmp_path / 'lostcloud.sqlite3') as con:
            con.execute("UPDATE tracks SET liked_at='2026' WHERE id='1'")
        page = client.get('/api/artists/by-track/2?offset=1').json()
        assert page['items'][0]['liked']
        assert Provider.calls == 1


def test_slow_artist_does_not_block_another_profile(tmp_path):
    started = Event()
    release = Event()

    class SlowProvider(ArtistProvider):
        @staticmethod
        def artist_tracks(url, token):
            if url.endswith('/slow'):
                started.set()
                assert release.wait(5)
            return {'id': '1', 'name': 'Artist'}, []

    app = create_app(tmp_path, SlowProvider)
    with sqlite3.connect(tmp_path / 'lostcloud.sqlite3') as con:
        con.executemany(
            'INSERT INTO tracks (id,title,artist,permalink_url,added_at) VALUES (?,?,?,?,?)',
            [('1', 'Slow', 'Artist', 'https://soundcloud.com/a/slow', '2026'),
             ('2', 'Fast', 'Artist', 'https://soundcloud.com/b/fast', '2026')],
        )
    client = TestClient(app)
    with ThreadPoolExecutor(max_workers=2) as pool:
        slow = pool.submit(client.get, '/api/artists/by-track/1')
        try:
            assert started.wait(3)
            fast = pool.submit(client.get, '/api/artists/by-track/2')
            assert fast.result(timeout=3).status_code == 200
        finally:
            release.set()
        assert slow.result(timeout=3).status_code == 200


def test_concurrent_tracks_share_artist_refresh_and_expiry_skips_writes(tmp_path, monkeypatch):
    from types import SimpleNamespace

    from backend.routes import artists

    started = Event()
    second_lookup = Event()
    release = Event()
    calls = []
    now = 0
    artist_key = artists.artist_key

    def observe_lookup(url):
        if url.endswith("/other"):
            second_lookup.set()
        return artist_key(url)

    class Provider(ArtistProvider):
        @staticmethod
        def artist_tracks(url, token):
            calls.append(url)
            started.set()
            assert release.wait(5)
            return ArtistProvider.artist_tracks(url, token)

    monkeypatch.setattr(artists, "artist_key", observe_lookup)
    monkeypatch.setattr(artists, "time", SimpleNamespace(monotonic=lambda: now))
    with TestClient(create_app(tmp_path, Provider)) as client, sqlite3.connect(
        tmp_path / "lostcloud.sqlite3"
    ) as con:
        con.executemany(
            """INSERT INTO tracks (id,title,artist,permalink_url,added_at)
               VALUES (?, 'Title', 'Artist', ?, '2026')""",
            [("1", "https://soundcloud.com/a/old"), ("3", "https://soundcloud.com/a/other")],
        )
        con.commit()
        with ThreadPoolExecutor(max_workers=2) as pool:
            first = pool.submit(client.get, "/api/artists/by-track/1")
            try:
                assert started.wait(3)
                second = pool.submit(client.get, "/api/artists/by-track/3")
                assert second_lookup.wait(3)
            finally:
                release.set()
            assert first.result(timeout=3).json()["total"] == 2
            assert second.result(timeout=3).json()["total"] == 2
        assert len(calls) == 1
        con.executescript("""
            CREATE TRIGGER reject_update BEFORE UPDATE ON artist_tracks
            BEGIN SELECT RAISE(ABORT, 'unexpected update'); END;
        """)
        version = con.execute("PRAGMA data_version").fetchone()
        now = 301
        assert client.get("/api/artists/by-track/1").json()["total"] == 2
        assert len(calls) == 2
        assert con.execute("PRAGMA data_version").fetchone() == version
