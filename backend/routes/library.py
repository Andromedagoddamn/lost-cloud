"""Library metadata and explicit deletion."""

import gzip
import json
from hashlib import blake2s

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import JSONResponse, Response

from ..http_encoding import accepts_gzip
from ..storage import config, now, safe_file

LIBRARY = "permalink_url NOT LIKE '%/sets/%'"
TRACK_ORDER = " ORDER BY added_at DESC, id DESC"
TRACK_FIELDS = (
    "id, title, artist, duration, artwork_source, artwork_file, audio_file, "
    "downloaded_at, added_at, liked_at, released_at, likes_position, availability, permalink_url, "
    "local_only"
)


def catalog_items(rows, audio, artwork):
    items = []
    for row in rows:
        item = dict(row)
        artwork_source = item.pop("artwork_source")
        if artwork.contains(item.pop("artwork_file")):
            item["artwork_url"] = f"/api/artwork/{item['id']}"
        else:
            item["artwork_url"] = (
                artwork_source
                if artwork_source and artwork_source.startswith("https://i1.sndcdn.com/")
                else None
            )
        item["downloaded"] = audio.contains(item.pop("audio_file"))
        items.append(item)
    return items


def library_routes(archive, sync, reads):
    router = APIRouter()
    db = archive.connect
    audio, artwork = archive.audio, archive.artwork

    @router.get("/api/status")
    def status():
        files = archive.audio_files.snapshot()

        def build():
            with db() as con:
                con.execute("BEGIN")
                cfg = config(con)
                rows = con.execute(f"SELECT audio_file FROM tracks WHERE {LIBRARY}").fetchall()
                last = con.execute("SELECT * FROM runs ORDER BY id DESC LIMIT 1").fetchone()
            error = last["error"] if last else None
            if error == "Токен SoundCloud недействителен или истёк.":
                error = None
            return {
                "connected": bool(cfg.get("profile_url")),
                "can_like": bool(cfg.get("oauth_token")),
                "likes_revision": cfg.get("likes_revision"),
                "profile_url": cfg.get("profile_url", ""),
                "sync_running": bool(last and last["status"] == "running"),
                "active_run_id": last["id"] if last and last["status"] == "running" else None,
                "total_tracks": len(rows),
                "downloaded_tracks": sum(files.contains(row[0]) for row in rows),
                "last_sync": last["finished_at"] if last else None,
                "error": error,
            }

        return reads.json(None if files.symlinks else ("status",), build, revision=files.revision)

    def catalog_files(key):
        audio_files = archive.audio_files.snapshot()
        artwork_files = archive.artwork_files.snapshot()
        # A symlink can change validity without a change to this directory.
        if audio_files.symlinks or artwork_files.symlinks:
            key = None
        return audio_files, artwork_files, key, (audio_files.revision, artwork_files.revision)

    @router.get("/api/tracks")
    def tracks(q: str = "", offset: int = Query(0, ge=0), limit: int = Query(200, ge=1, le=500)):
        audio_files, artwork_files, key, revision = catalog_files(("tracks", q, offset, limit))

        def build():
            where, params = LIBRARY, ()
            if q:
                needle = "%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
                where += " AND (title LIKE ? ESCAPE '\\' OR artist LIKE ? ESCAPE '\\')"
                params = (needle, needle)
            with db() as con:
                con.execute("BEGIN")
                total = con.execute(
                    f"SELECT count(*) FROM tracks WHERE {where}", params
                ).fetchone()[0]
                rows = con.execute(
                    f"SELECT {TRACK_FIELDS} FROM tracks WHERE {where}{TRACK_ORDER} LIMIT ? OFFSET ?",
                    (*params, limit, offset),
                ).fetchall()
            return {"items": catalog_items(rows, audio_files, artwork_files), "total": total}

        return reads.json(key, build, revision=revision)

    @router.get("/api/tracks/snapshot")
    def snapshot(request: Request):
        audio_files, artwork_files, key, revision = catalog_files(("catalog",))

        def build():
            with db() as con:
                con.row_factory = None
                rows = con.execute(
                    f"SELECT {TRACK_FIELDS} FROM tracks WHERE {LIBRARY}{TRACK_ORDER}"
                )
                if not audio_files.symlinks and not artwork_files.symlinks:
                    reg_audio = audio_files.regular
                    reg_artwork = artwork_files.regular
                    items = [
                        {
                            "id": tid,
                            "title": title,
                            "artist": artist,
                            "duration": duration,
                            "downloaded_at": downloaded_at,
                            "added_at": added_at,
                            "liked_at": liked_at,
                            "released_at": released_at,
                            "likes_position": likes_position,
                            "availability": availability,
                            "permalink_url": permalink_url,
                            "local_only": local_only,
                            "artwork_url": (
                                f"/api/artwork/{tid}"
                                if artwork_file in reg_artwork
                                else (
                                    artwork_source
                                    if artwork_source
                                    and artwork_source.startswith("https://i1.sndcdn.com/")
                                    else None
                                )
                            ),
                            "downloaded": audio_file in reg_audio,
                        }
                        for (
                            tid,
                            title,
                            artist,
                            duration,
                            artwork_source,
                            artwork_file,
                            audio_file,
                            downloaded_at,
                            added_at,
                            liked_at,
                            released_at,
                            likes_position,
                            availability,
                            permalink_url,
                            local_only,
                        ) in rows
                    ]
                else:
                    con.row_factory = None
                    items = [
                        {
                            "id": tid,
                            "title": title,
                            "artist": artist,
                            "duration": duration,
                            "downloaded_at": downloaded_at,
                            "added_at": added_at,
                            "liked_at": liked_at,
                            "released_at": released_at,
                            "likes_position": likes_position,
                            "availability": availability,
                            "permalink_url": permalink_url,
                            "local_only": local_only,
                            "artwork_url": (
                                f"/api/artwork/{tid}"
                                if artwork_files.contains(artwork_file)
                                else (
                                    artwork_source
                                    if artwork_source
                                    and artwork_source.startswith("https://i1.sndcdn.com/")
                                    else None
                                )
                            ),
                            "downloaded": audio_files.contains(audio_file),
                        }
                        for (
                            tid,
                            title,
                            artist,
                            duration,
                            artwork_source,
                            artwork_file,
                            audio_file,
                            downloaded_at,
                            added_at,
                            liked_at,
                            released_at,
                            likes_position,
                            availability,
                            permalink_url,
                            local_only,
                        ) in rows
                    ]
            body = json.dumps(
                {"items": items, "total": len(items)}, ensure_ascii=False, separators=(",", ":")
            ).encode("utf-8")
            return body, gzip.compress(body, compresslevel=1, mtime=0), blake2s(body).hexdigest()

        body, compressed, digest = reads.get(key, build, revision=revision)
        tag = f'"{digest}"'
        headers = {
            "ETag": f"W/{tag}",
            "Vary": "Accept-Encoding",
            "Cache-Control": "private, no-cache",
        }
        matches = request.headers.get("if-none-match", "").split(",")
        if any(value.strip().removeprefix("W/") in ("*", tag) for value in matches):
            return Response(status_code=304, headers=headers)
        if accepts_gzip(request.headers.get("accept-encoding", "")):
            body = compressed
            headers["Content-Encoding"] = "gzip"
        return Response(body, media_type="application/json", headers=headers)

    @router.delete("/api/tracks/{track_id}")
    def delete_track(track_id: str):
        with sync.while_idle("Дождитесь завершения синхронизации перед удалением."):
            with db() as con:
                row = con.execute("SELECT * FROM tracks WHERE id=?", (track_id,)).fetchone()
                if not row:
                    raise HTTPException(404, "Трек не найден.")
                con.execute("INSERT OR REPLACE INTO deleted_tracks VALUES (?,?)", (track_id, now()))
                for folder, field in ((audio, "audio_file"), (artwork, "artwork_file")):
                    path = safe_file(folder, row[field])
                    if path:
                        path.unlink()
                con.execute("DELETE FROM tracks WHERE id=?", (track_id,))
            return {"deleted": True, "id": track_id}

    return router
