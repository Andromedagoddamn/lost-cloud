"""Library metadata and explicit deletion."""

from fastapi import APIRouter, HTTPException, Query

from ..storage import config, now, safe_file


def library_routes(archive, sync):
    router = APIRouter()
    db = archive.connect
    audio, artwork = archive.audio, archive.artwork

    @router.get("/api/status")
    def status():
        with db() as con:
            cfg = config(con)
            total = con.execute(
                "SELECT count(*) FROM tracks WHERE permalink_url NOT LIKE '%/sets/%'"
            ).fetchone()[0]
            downloaded = sum(
                bool(safe_file(audio, row["audio_file"]))
                for row in con.execute(
                    "SELECT audio_file FROM tracks WHERE permalink_url NOT LIKE '%/sets/%'"
                )
            )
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
                "total_tracks": total,
                "downloaded_tracks": downloaded,
                "last_sync": last["finished_at"] if last else None,
                "error": error,
            }

    @router.get("/api/tracks")
    def tracks(q: str = "", offset: int = Query(0, ge=0), limit: int = Query(200, ge=1, le=500)):
        needle = "%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        where = "WHERE permalink_url NOT LIKE '%/sets/%' AND (title LIKE ? ESCAPE '\\' OR artist LIKE ? ESCAPE '\\')"
        with db() as con:
            total = con.execute(
                "SELECT count(*) FROM tracks " + where, (needle, needle)
            ).fetchone()[0]
            rows = con.execute(
                "SELECT * FROM tracks "
                + where
                + " ORDER BY added_at DESC, id DESC LIMIT ? OFFSET ?",
                (needle, needle, limit, offset),
            ).fetchall()
            return {
                "items": [
                    {
                        "id": row["id"],
                        "title": row["title"],
                        "artist": row["artist"],
                        "duration": row["duration"],
                        "artwork_url": f"/api/artwork/{row['id']}"
                        if safe_file(artwork, row["artwork_file"])
                        else row["artwork_source"] if row["artwork_source"] and row["artwork_source"].startswith("https://i1.sndcdn.com/")
                        else None,
                        "downloaded": bool(safe_file(audio, row["audio_file"])),
                        "downloaded_at": row["downloaded_at"],
                        "added_at": row["added_at"],
                        "liked_at": row["liked_at"],
                        "released_at": row["released_at"],
                        "likes_position": row["likes_position"],
                        "availability": row["availability"],
                        "permalink_url": row["permalink_url"],
                    }
                    for row in rows
                ],
                "total": total,
            }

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
