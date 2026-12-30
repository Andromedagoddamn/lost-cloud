"""Background synchronization; never removes archived tracks automatically."""

import json
import re
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import contextmanager
from itertools import islice
from threading import Lock, Thread
from time import monotonic

from fastapi import HTTPException

from maintenance import project_root

from . import provider
from .likes import prune_old_run_tracks, save_likes_order
from .media import atomic_write
from .storage import config, now, safe_file

TRACK_BATCH_SIZE = 2048
PROBE_BATCH_SIZE = provider.PROBE_BATCH_SIZE
PROBE_WORKERS = 8
ARCHIVE_TRACK = """INSERT INTO tracks (id,title,artist,duration,artwork_source,permalink_url,added_at,liked_at)
    VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET title=excluded.title,
    artist=CASE WHEN excluded.artist='Неизвестный исполнитель' THEN tracks.artist ELSE excluded.artist END,
    duration=COALESCE(excluded.duration, tracks.duration),
    artwork_source=COALESCE(excluded.artwork_source, tracks.artwork_source),
    permalink_url=excluded.permalink_url, local_only=0, availability=?9
    WHERE tracks.title IS NOT excluded.title
       OR (excluded.artist != 'Неизвестный исполнитель' AND tracks.artist IS NOT excluded.artist)
       OR tracks.duration IS NOT COALESCE(excluded.duration, tracks.duration)
       OR tracks.artwork_source IS NOT COALESCE(excluded.artwork_source, tracks.artwork_source)
       OR tracks.permalink_url IS NOT excluded.permalink_url
       OR tracks.local_only IS NOT 0 OR tracks.availability IS NOT ?9"""
RECORD_TRACK = "INSERT OR REPLACE INTO run_tracks VALUES (?,?,?,?,?,?)"


def archive_values(ident, track, availability):
    return (
        ident,
        track["title"],
        track["artist"],
        track.get("duration"),
        track.get("artwork_source"),
        track["permalink_url"],
        now(),
        track.get("liked_at"),
        availability,
    )


def record_existing(con, pending):
    con.executemany(ARCHIVE_TRACK, (values for values, _ in pending))
    con.executemany(RECORD_TRACK, (outcome for _, outcome in pending))


def complete(con, run_id):
    con.execute("UPDATE runs SET status='completed', finished_at=? WHERE id=?", (now(), run_id))
    prune_old_run_tracks(con)


def likes_revision(con):
    return tuple(
        con.execute(
            """SELECT (SELECT value FROM settings WHERE key='profile_url'),
                  (SELECT max(id) FROM runs),
                  (SELECT status FROM runs ORDER BY id DESC LIMIT 1)"""
        ).fetchone()
    )


class SyncService:
    def __init__(self, archive, provider_module):
        self.archive = archive
        self.provider = provider_module
        self.lock = Lock()
        self.completion = None
        self.dist = project_root() / "frontend/dist"
        self.current_download = None

    def publish(self, filename, data):
        try:
            if self.dist.is_dir():
                atomic_write(self.dist / filename, json.dumps(data).encode())
        except OSError:
            # The frontend build can be absent, read-only or replaced mid-write.
            pass

    def set_current_download(self, ident):
        if self.current_download != ident:
            self.current_download = ident
            self.publish("current-download.json", {"id": ident})

    def clear_interrupted_download(self):
        # A previous process may have exited before download_audio's finally block.
        try:
            snapshot = json.loads((self.dist / "current-download.json").read_bytes())
        except (OSError, ValueError):
            return
        if isinstance(snapshot, dict) and snapshot.get("id") is not None:
            self.publish("current-download.json", {"id": None})

    def refresh_likes_order(self, stop):
        if self.lock.locked():
            return False
        with self.archive.connect() as con:
            revision = likes_revision(con)
        profile, _, status = revision
        if not profile or status == "running" or stop.is_set():
            return False

        # Do not keep a writer or the sync lock while fetching the listing.
        likes = []
        for track in self.provider.likes(profile, None):
            if stop.is_set() or self.lock.locked():
                return False
            likes.append(track)
        if not self.lock.acquire(blocking=False):
            return False
        try:
            with self.archive.connect() as con:
                con.execute("BEGIN IMMEDIATE")
                if stop.is_set() or likes_revision(con) != revision:
                    return False
                ids = save_likes_order(con, likes)
            self.publish("likes-order.json", {"ids": ids})
            return True
        finally:
            self.lock.release()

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
            done = Future()
            self.completion = (run_id, done)
            worker = Thread(
                target=self.run,
                args=(run_id, cfg["profile_url"], None, done),
                daemon=True,
            )
            try:
                worker.start()
            except RuntimeError:
                with self.archive.connect() as con:
                    con.execute(
                        "UPDATE runs SET status='failed', finished_at=?, error=? WHERE id=?",
                        (now(), "Не удалось запустить синхронизацию.", run_id),
                    )
                done.set_result(None)
                raise
        except BaseException:
            self.lock.release()
            raise
        return {"id": run_id, "started_at": started, "status": "running"}

    def run(self, run_id, profile_url, token, done=None):
        db = self.archive.connect
        provider_module = self.provider
        try:
            seen = set()
            likes = []
            with db() as con:
                archived = {
                    ident: (audio_file, artwork_file)
                    for ident, audio_file, artwork_file in con.execute(
                        """SELECT id, audio_file, artwork_file FROM tracks
                           WHERE NOT EXISTS (SELECT 1 FROM deleted_tracks WHERE id=tracks.id)"""
                    )
                }
            audio, artwork = self.archive.audio_files, self.archive.artwork_files
            audio_files, artwork_files = audio.snapshot(), artwork.snapshot()
            inventory_expires = monotonic() + 0.1
            pending = []

            try:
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
                    files = archived.get(ident)
                    # Bound how long a streaming listing uses one filesystem view.
                    timestamp = monotonic()
                    if files and timestamp >= inventory_expires:
                        audio_files, artwork_files = audio.snapshot(), artwork.snapshot()
                        inventory_expires = timestamp + 0.1
                    if (
                        files
                        and audio_files.contains(files[0])
                        and artwork_files.contains(files[1])
                    ):
                        pending.append(
                            (
                                archive_values(ident, track, "available"),
                                (run_id, ident, track["title"], track["artist"], "existing", None),
                            )
                        )
                        if len(pending) == TRACK_BATCH_SIZE:
                            self.flush_existing(pending)
                    else:
                        self.flush_existing(pending)
                        self.archive_track(run_id, track, token)
                self.finish(run_id, seen, likes, pending, token)
            except Exception:
                # Preserve the prefix already returned if the upstream listing fails.
                self.flush_existing(pending)
                raise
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
            if done is not None:
                done.set_result(None)

    def flush_existing(self, pending):
        if pending:
            rows = pending[:]
            pending.clear()
            with self.archive.connect() as con:
                record_existing(con, rows)

    def archive_track(self, run_id, track, token):
        db = self.archive.connect
        audio, artwork = self.archive.audio, self.archive.artwork
        provider_module = self.provider
        ident = str(track["id"])
        with db() as con:
            if con.execute("SELECT 1 FROM deleted_tracks WHERE id=?", (ident,)).fetchone():
                return
            old = con.execute("SELECT * FROM tracks WHERE id=?", (ident,)).fetchone()
            existing_audio = old and safe_file(audio, old["audio_file"])
            con.execute(
                ARCHIVE_TRACK,
                archive_values(ident, track, "available" if existing_audio else "unknown"),
            )
        if existing_audio:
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
                RECORD_TRACK,
                (run_id, ident, track["title"], track["artist"], result, error),
            )

    def download_audio(self, ident, track, token):
        audio = self.archive.audio
        self.set_current_download(ident)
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
        finally:
            self.set_current_download(None)

    def finish(self, run_id, seen, likes, pending, token):
        db = self.archive.connect
        provider_module = self.provider
        with db() as con:
            prior = [
                dict(row)
                for row in con.execute(
                    "SELECT * FROM tracks WHERE local_only=0 AND permalink_url NOT LIKE '%/sets/%'"
                )
                if row["id"] not in seen
            ]

        def probe(track):
            try:
                availability = provider_module.probe(track, token)
            except Exception:
                return "unknown"
            return (
                availability if availability in ("unliked", "unavailable", "unknown") else "unknown"
            )

        def start_probes(batch):
            batch_probe = getattr(provider_module, "probe_batch", None)
            if not batch or not callable(batch_probe):
                return pool.map(probe, batch)
            future = pool.submit(batch_probe, [track["id"] for track in batch])

            def results():
                # Missing IDs and failed requests are inconclusive. Only a
                # permalink probe can distinguish a takedown from a private track.
                try:
                    statuses = future.result()
                except Exception:
                    statuses = {}
                if not isinstance(statuses, dict):
                    statuses = {}
                missing = [track for track in batch if statuses.get(track["id"]) != "unliked"]
                fallback = pool.map(probe, missing)
                for track in batch:
                    yield "unliked" if statuses.get(track["id"]) == "unliked" else next(fallback)

            return results()

        # Map preserves insertion order for sync history, even if requests finish out of order.
        with ThreadPoolExecutor(max_workers=PROBE_WORKERS) as pool:
            tracks = iter(prior)
            batch = list(islice(tracks, PROBE_BATCH_SIZE))
            outcomes = start_probes(batch)
            # Publish order only after a full upstream listing. Probes can run during this commit.
            with db() as con:
                con.execute("BEGIN IMMEDIATE")
                record_existing(con, pending)
                save_likes_order(con, likes)
                if not batch:
                    complete(con, run_id)
            pending.clear()

            while batch:
                results = list(zip(batch, outcomes))
                batch = list(islice(tracks, PROBE_BATCH_SIZE))
                outcomes = start_probes(batch)
                with db() as con:
                    con.executemany(
                        "UPDATE tracks SET availability=?1 WHERE id=?2 AND availability IS NOT ?1",
                        ((status, track["id"]) for track, status in results),
                    )
                    con.executemany(
                        RECORD_TRACK,
                        (
                            (run_id, track["id"], track["title"], track["artist"], status, None)
                            for track, status in results
                        ),
                    )
                    if not batch:
                        complete(con, run_id)
