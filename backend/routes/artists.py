"""SoundCloud artist profiles and tracks outside the local archive."""

import re
import time
from collections import OrderedDict
from threading import Lock
from weakref import WeakValueDictionary

from fastapi import APIRouter, HTTPException, Query

from .. import provider
from ..storage import now, safe_file

UPSERT_ARTIST_TRACK = """
    INSERT INTO artist_tracks (id,title,artist,duration,artwork_url,permalink_url,released_at)
    VALUES (:id,:title,:artist,:duration,:artwork_url,:permalink_url,:released_at)
    ON CONFLICT(id) DO UPDATE SET title=excluded.title, artist=excluded.artist,
        duration=excluded.duration, artwork_url=excluded.artwork_url,
        permalink_url=excluded.permalink_url, released_at=excluded.released_at
    WHERE artist_tracks.title IS NOT excluded.title
       OR artist_tracks.artist IS NOT excluded.artist
       OR artist_tracks.duration IS NOT excluded.duration
       OR artist_tracks.artwork_url IS NOT excluded.artwork_url
       OR artist_tracks.permalink_url IS NOT excluded.permalink_url
       OR artist_tracks.released_at IS NOT excluded.released_at
"""


def archived_tracks(con, items):
    if not items:
        return {}
    ids = [item["id"] for item in items]
    rows = con.execute(
        f"SELECT id, audio_file, artwork_file, availability, liked_at, likes_position "
        f"FROM tracks WHERE id IN ({','.join('?' for _ in ids)})",
        ids,
    )
    return {row["id"]: row for row in rows}


def track_page(archive, items, archived, *, include_library=False):
    audio = archive.audio_files.snapshot() if archived else None
    artwork = archive.artwork_files.snapshot() if archived else None
    page = []
    for item in items:
        existing = archived.get(item["id"])
        availability = existing["availability"] if existing else "unknown"
        liked = bool(
            existing
            and availability not in ("unliked", "unavailable")
            and (existing["liked_at"] or existing["likes_position"] is not None)
        )
        has_artwork = item["artwork_url"] or (existing and artwork.contains(existing["artwork_file"]))
        track = {
            **item,
            "liked": liked,
            "downloaded": bool(existing and audio.contains(existing["audio_file"])),
            "availability": availability,
            "artwork_url": f"/api/artwork/{item['id']}" if has_artwork else None,
        }
        if include_library:
            track["in_library"] = existing is not None
        page.append(track)
    return page


def artist_key(url):
    # Public track permalinks share an uploader slug. Keep other URLs independent.
    match = re.fullmatch(r"https?://(?:(?:www|m)\.)?soundcloud\.com/([\w-]+)/[^/?#]+/?", url)
    return match[1] if match else url


def artist_routes(archive, service):
    router = APIRouter()
    profiles = OrderedDict()
    lock = Lock()
    artist_locks = WeakValueDictionary()

    def cached_profile(key):
        with lock:
            timestamp = time.monotonic()
            for artist_id, (expires, keys, profile) in reversed(profiles.items()):
                if expires > timestamp and key in keys:
                    profiles.move_to_end(artist_id)
                    return profile
        return None

    def cached_profile_by_id(artist_id):
        with lock:
            entry = profiles.get(artist_id)
            if entry and entry[0] > time.monotonic():
                profiles.move_to_end(artist_id)
                return entry[2]
        return None

    def store_profile(artist, items, extra_key=None):
        with archive.connect() as con:
            con.executemany(UPSERT_ARTIST_TRACK, items)
        profile = artist, items
        keys = {artist_key(item['permalink_url']) for item in items if item.get('permalink_url')}
        if extra_key:
            keys.add(extra_key)
        with lock:
            profiles[artist['id']] = (time.monotonic() + 300, keys, profile)
            profiles.move_to_end(artist['id'])
            if len(profiles) > 32:
                profiles.popitem(last=False)
        return profile

    def build_page(artist, items, offset, limit):
        page_items = items[offset:offset + limit]
        with archive.connect() as con:
            archived = archived_tracks(con, page_items)
        page = track_page(archive, page_items, archived, include_library=True)
        return {
            'artist': artist,
            'items': page,
            'total': len(items),
            'next_offset': offset + limit if offset + limit < len(items) else None,
        }

    @router.get('/api/artists/by-track/{track_id}')
    def artist_by_track(track_id: str, offset: int = Query(0, ge=0), limit: int = Query(50, ge=1, le=200)):
        if not re.fullmatch(r'\d+', track_id):
            raise HTTPException(404, 'Трек не найден.')
        with archive.connect() as con:
            row = con.execute('SELECT permalink_url FROM tracks WHERE id=? UNION ALL SELECT permalink_url FROM artist_tracks WHERE id=? LIMIT 1', (track_id, track_id)).fetchone()
        if not row:
            raise HTTPException(404, 'Трек не найден.')
        try:
            url = row['permalink_url']
            key = artist_key(url)
            with lock:
                artist_lock = artist_locks.setdefault(('track', key), Lock())
            # A slow SoundCloud response for one artist must not block another.
            with artist_lock:
                profile = cached_profile(key)
                if profile is None:
                    artist, items = service.provider.artist_tracks(url, None)
                    profile = store_profile(artist, items, extra_key=key)
                artist, items = profile
            return build_page(artist, items, offset, limit)
        except provider.ProviderError as exc:
            raise HTTPException(502, str(exc)) from exc
        except Exception as exc:
            raise HTTPException(502, 'Не удалось загрузить страницу исполнителя SoundCloud.') from exc

    @router.get('/api/artists/{artist_id}/tracks')
    def artist_tracks_by_id(artist_id: str, offset: int = Query(0, ge=0), limit: int = Query(50, ge=1, le=200)):
        if not re.fullmatch(r'\d+', artist_id):
            raise HTTPException(404, 'Исполнитель не найден.')
        fetch_fn = getattr(service.provider, 'artist_tracks_by_id', None)
        if fetch_fn is None:
            raise HTTPException(501, 'Загрузка профиля исполнителя не поддерживается.')
        try:
            with lock:
                artist_lock = artist_locks.setdefault(('artist', artist_id), Lock())
            with artist_lock:
                profile = cached_profile_by_id(artist_id)
                if profile is None:
                    artist, items = fetch_fn(artist_id, None)
                    profile = store_profile(artist, items)
                artist, items = profile
            return build_page(artist, items, offset, limit)
        except provider.ProviderError as exc:
            raise HTTPException(502, str(exc)) from exc
        except Exception as exc:
            raise HTTPException(502, 'Не удалось загрузить страницу исполнителя SoundCloud.') from exc

    @router.post('/api/artists/tracks/{track_id}/like')
    def like(track_id: str):
        if not re.fullmatch(r'\d+', track_id):
            raise HTTPException(404, 'Трек не найден.')
        with archive.connect() as con:
            track = con.execute('SELECT * FROM artist_tracks WHERE id=?', (track_id,)).fetchone()
        if not track:
            raise HTTPException(404, 'Трек не найден.')
        try:
            name, details = service.provider.download(dict(track), None, archive.audio)
            if not safe_file(archive.audio, name):
                raise provider.ProviderError('Не удалось сохранить аудиофайл.')
            artwork_file = service.provider.artwork(
                track['artwork_url'], track_id, archive.artwork
            )
        except Exception as exc:
            raise HTTPException(502, 'Не удалось добавить трек в архив.') from exc
        track = {**dict(track), **details}
        with archive.connect() as con:
            con.execute('DELETE FROM deleted_tracks WHERE id=?', (track_id,))
            con.execute('''INSERT INTO tracks
                (id,title,artist,duration,artwork_source,artwork_file,permalink_url,
                 audio_file,downloaded_at,added_at,liked_at,released_at,availability)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,'available')
                ON CONFLICT(id) DO UPDATE SET title=excluded.title, artist=excluded.artist,
                duration=excluded.duration, artwork_source=excluded.artwork_source,
                artwork_file=excluded.artwork_file, permalink_url=excluded.permalink_url,
                audio_file=excluded.audio_file, downloaded_at=excluded.downloaded_at,
                availability='available' ''',
                (track_id, track['title'], track['artist'], track['duration'],
                 track.get('artwork_source') or track['artwork_url'], artwork_file,
                 track['permalink_url'], name, now(), now(), now(), track['released_at']))
        return {'liked': True, 'id': track_id}

    return router
