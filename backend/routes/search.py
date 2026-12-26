"""Public SoundCloud track search."""

from fastapi import APIRouter, HTTPException, Query

from ..storage import now, safe_file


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
                con.executemany('''INSERT INTO artist_tracks
                    (id,title,artist,duration,artwork_url,permalink_url,released_at)
                    VALUES (:id,:title,:artist,:duration,:artwork_url,:permalink_url,:released_at)
                    ON CONFLICT(id) DO UPDATE SET title=excluded.title, artist=excluded.artist,
                    duration=excluded.duration, artwork_url=excluded.artwork_url,
                    permalink_url=excluded.permalink_url, released_at=excluded.released_at''', items)
                ids = [item['id'] for item in items]
                archived = {}
                if ids:
                    placeholders = ','.join('?' for _ in ids)
                    archived = {row['id']: row for row in con.execute(
                        f'SELECT id,audio_file,artwork_file,availability,liked_at,likes_position FROM tracks WHERE id IN ({placeholders})', ids)}
            result = []
            for item in items:
                existing = archived.get(item['id'])
                liked = bool(existing and existing['availability'] not in ('unliked', 'unavailable') and (existing['liked_at'] or existing['likes_position'] is not None))
                result.append({**item, 'liked': liked, 'in_library': existing is not None,
                    'downloaded': bool(existing and safe_file(archive.audio, existing['audio_file'])),
                    'availability': existing['availability'] if existing else 'unknown',
                    'artwork_url': f"/api/artwork/{item['id']}" if item['artwork_url'] or (existing and safe_file(archive.artwork, existing['artwork_file'])) else None})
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
