"""Public SoundCloud track search."""

from fastapi import APIRouter, HTTPException, Query

from ..storage import now
from .artists import UPSERT_ARTIST_TRACK, archived_tracks, track_page


def search_routes(archive, service, media):
    router = APIRouter()

    @router.get('/api/search/tracks')
    def search_tracks(q: str = Query(..., min_length=1, max_length=200),
                      offset: int = Query(0, ge=0, le=100000),
                      limit: int = Query(50, ge=1, le=200)):
        q = q.strip()
        if not q:
            raise HTTPException(422, 'Некорректные данные запроса.')
        try:
            items, has_next = service.provider.search_tracks(q, offset, limit)
            with archive.connect() as con:
                con.executemany(UPSERT_ARTIST_TRACK, items)
                archived = archived_tracks(con, items)
            result = track_page(archive, items, archived, include_library=True)
            return {'items': result, 'next_offset': offset + limit if has_next and offset + limit <= 100000 else None}
        except Exception as exc:
            raise HTTPException(502, 'Не удалось выполнить поиск SoundCloud.') from exc

    @router.get('/api/search/artists')
    def search_artists(q: str = Query(..., min_length=1, max_length=200),
                       offset: int = Query(0, ge=0, le=100000),
                       limit: int = Query(20, ge=1, le=200)):
        q = q.strip()
        if not q:
            raise HTTPException(422, 'Некорректные данные запроса.')
        search_fn = getattr(service.provider, 'search_artists', None)
        if search_fn is None:
            raise HTTPException(501, 'Поиск исполнителей не поддерживается.')
        try:
            items, has_next = search_fn(q, offset, limit)
            return {
                'items': items,
                'next_offset': offset + limit if has_next and offset + limit <= 100000 else None,
            }
        except Exception as exc:
            raise HTTPException(502, 'Не удалось выполнить поиск исполнителей SoundCloud.') from exc

    @router.put('/api/library/tracks/{track_id}')
    def save_track(track_id: str):
        with archive.connect() as con:
            if con.execute('SELECT 1 FROM tracks WHERE id=?', (track_id,)).fetchone():
                return {'in_library': True}
            track = con.execute('SELECT * FROM artist_tracks WHERE id=?', (track_id,)).fetchone()
        if not track:
            raise HTTPException(404, 'Трек не найден.')

        # Reuse the playback cache and keep an independent archive link to the audio.
        source = media.audio_path(track_id)
        destination = archive.audio / ('local-' + source.name)
        with archive.connect() as con:
            con.execute('BEGIN IMMEDIATE')
            if not con.execute('SELECT 1 FROM tracks WHERE id=?', (track_id,)).fetchone():
                if not destination.exists():
                    destination.hardlink_to(source)
                timestamp = now()
                con.execute("""
                    INSERT INTO tracks (id, title, artist, duration, artwork_source,
                        permalink_url, released_at, audio_file, added_at, downloaded_at,
                        local_only, availability)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 'available')
                """, (track_id, track['title'], track['artist'], track['duration'],
                      track['artwork_url'], track['permalink_url'], track['released_at'],
                      destination.name, timestamp, timestamp))
                con.execute('DELETE FROM deleted_tracks WHERE id=?', (track_id,))
        return {'in_library': True}

    return router
