"""Background synchronization; never removes archived tracks automatically."""

import re
from contextlib import contextmanager
from threading import Lock, Thread

from fastapi import HTTPException

from . import provider
from .likes import save_likes_order
from .storage import config, now, safe_file


class SyncService:
    def __init__(self, archive, provider_module):
        self.archive = archive
        self.provider = provider_module
        self.lock = Lock()

    @contextmanager
    def while_idle(self, conflict_message):
        if not self.lock.acquire(blocking=False):
            raise HTTPException(409, conflict_message)
        try:
            yield
        finally:
            self.lock.release()

    def start(self):
        if not self.lock.acquire(blocking=False):
            raise HTTPException(409, "Синхронизация уже выполняется.")
        try:
            with self.archive.connect() as con:
                cfg = config(con)
                if not cfg.get("profile_url"):
                    raise HTTPException(400, "Сначала подключите профиль SoundCloud.")
                started = now()
                cursor = con.execute(
                    "INSERT INTO runs (started_at,status) VALUES (?, 'running')", (started,)
                )
                run_id = cursor.lastrowid
            Thread(
                target=self.run,
                args=(run_id, cfg["profile_url"], None),
                daemon=True,
            ).start()
        except BaseException:
            self.lock.release()
            raise
        return {"id": run_id, "started_at": started, "status": "running"}

    def run(self, run_id, profile_url, token):
        db = self.archive.connect
        provider_module = self.provider
        try:
            seen = set()
            likes = []
            for track in provider_module.likes(profile_url, token):
                ident = str(track.get("id", ""))
                if not re.fullmatch(r"\d+", ident) or ident in seen:
                    continue
                seen.add(ident)
                likes.append(
                    {
                        "id": ident,
                        "liked_at": track.get("liked_at"),
                        "released_at": track.get("released_at"),
                    }
                )
                self.archive_track(run_id, track, token)
            # Publish only after the upstream listing was fully traversed.
            with db() as con:
                con.execute("BEGIN IMMEDIATE")
                save_likes_order(con, likes)
            self.probe_missing(run_id, seen, token)
            with db() as con:
                con.execute(
                    "UPDATE runs SET status='completed', finished_at=? WHERE id=?", (now(), run_id)
                )
        except Exception as exc:
            error = (
                str(exc)
                if isinstance(exc, provider.ProviderError)
                else "Не удалось получить список лайков SoundCloud. Проверьте профиль и подключение."
            )
            with db() as con:
                con.execute(
                    "UPDATE runs SET status='failed', finished_at=?, error=? WHERE id=?",
                    (now(), error, run_id),
                )
        finally:
            self.lock.release()

    def archive_track(self, run_id, track, token):
        db = self.archive.connect
        audio, artwork = self.archive.audio, self.archive.artwork
        provider_module = self.provider
        ident = str(track["id"])
        with db() as con:
            if con.execute("SELECT 1 FROM deleted_tracks WHERE id=?", (ident,)).fetchone():
                return
            old = con.execute("SELECT * FROM tracks WHERE id=?", (ident,)).fetchone()
            con.execute(
                """INSERT INTO tracks (id,title,artist,duration,artwork_source,permalink_url,added_at,liked_at)
                VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title,
                artist=CASE WHEN excluded.artist='Неизвестный исполнитель' THEN tracks.artist ELSE excluded.artist END,
                duration=COALESCE(excluded.duration, tracks.duration),
                artwork_source=COALESCE(excluded.artwork_source, tracks.artwork_source),
                permalink_url=excluded.permalink_url, availability='unknown' """,
                (
                    ident,
                    track["title"],
                    track["artist"],
                    track.get("duration"),
                    track.get("artwork_source"),
                    track["permalink_url"],
                    now(),
                    track.get("liked_at"),
                ),
            )
        if old and safe_file(audio, old["audio_file"]):
            result, error = "existing", None
        else:
            result, error = self.download_audio(ident, track, token)
        if not old or not safe_file(artwork, old["artwork_file"]):
            try:
                name = provider_module.artwork(track.get("artwork_source"), ident, artwork)
                if safe_file(artwork, name):
                    with db() as con:
                        con.execute("UPDATE tracks SET artwork_file=? WHERE id=?", (name, ident))
            except Exception:
                pass
        with db() as con:
            con.execute(
                "INSERT OR REPLACE INTO run_tracks VALUES (?,?,?,?,?,?)",
                (run_id, ident, track["title"], track["artist"], result, error),
            )

    def download_audio(self, ident, track, token):
        audio = self.archive.audio
        try:
            name, details = self.provider.download(track, token, audio)
            if not safe_file(audio, name):
                raise ValueError("Missing audio file")
            track.update(details)
            with self.archive.connect() as con:
                con.execute(
                    """UPDATE tracks SET audio_file=?, downloaded_at=?, title=?, artist=?,
                    duration=?, artwork_source=?, permalink_url=?, availability='available',
                    released_at=COALESCE(?, released_at) WHERE id=?""",
                    (
                        name,
                        now(),
                        track["title"],
                        track["artist"],
                        track.get("duration"),
                        track.get("artwork_source"),
                        track["permalink_url"],
                        track.get("released_at"),
                        ident,
                    ),
                )
            return "downloaded", None
        except Exception:
            return "failed", "Не удалось скачать трек."

    def probe_missing(self, run_id, seen, token):
        db = self.archive.connect
        provider_module = self.provider
        with db() as con:
            prior = [
                dict(row)
                for row in con.execute(
                    "SELECT * FROM tracks WHERE permalink_url NOT LIKE '%/sets/%'"
                ).fetchall()
                if row["id"] not in seen
            ]
        for track in prior:
            try:
                availability = provider_module.probe(track, token)
                if availability not in ("unliked", "unavailable", "unknown"):
                    availability = "unknown"
            except Exception:
                availability = "unknown"
            with db() as con:
                con.execute(
                    "UPDATE tracks SET availability=? WHERE id=?", (availability, track["id"])
                )
                con.execute(
                    "INSERT OR REPLACE INTO run_tracks VALUES (?,?,?,?,?,?)",
                    (run_id, track["id"], track["title"], track["artist"], availability, None),
                )
