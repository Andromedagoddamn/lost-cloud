"""Locate and cache audio and artwork for archived and artist tracks."""

import os
import tempfile
from pathlib import Path
from threading import Lock, Semaphore
from weakref import WeakValueDictionary

from fastapi import HTTPException

from .storage import safe_file


def atomic_write(path, content):
    """Publish complete media bytes in one rename on the destination filesystem."""
    temporary = tempfile.NamedTemporaryFile(dir=path.parent, suffix=".tmp", delete=False)
    try:
        with temporary:
            temporary.write(content)
        os.replace(temporary.name, path)
    except BaseException:
        Path(temporary.name).unlink(missing_ok=True)
        raise


class MediaFiles:
    def __init__(self, archive, provider):
        self.archive = archive
        self.provider = provider
        self.artist_audio = archive.data / "artist-audio"
        self.artist_audio.mkdir(exist_ok=True)
        self.artist_artwork = archive.data / "artist-artwork"
        self.artist_artwork.mkdir(exist_ok=True)
        self.lock = Lock()
        self.pending = WeakValueDictionary()
        self.audio_slots = Semaphore(2)
        self.artwork_slots = Semaphore(4)

    def media_lock(self, kind, track_id):
        with self.lock:
            return self.pending.setdefault((kind, track_id), Lock())

    def audio_path(self, track_id, allow_download=True):
        with self.archive.connect() as con:
            row = con.execute("SELECT audio_file FROM tracks WHERE id=?", (track_id,)).fetchone()
            path = safe_file(self.archive.audio, row["audio_file"]) if row else None
        if path is not None:
            return path

        if not allow_download:
            with self.archive.connect() as con:
                remote = con.execute(
                    "SELECT audio_file FROM artist_tracks WHERE id=?", (track_id,)
                ).fetchone()
            path = safe_file(self.artist_audio, remote["audio_file"]) if remote else None
            if path:
                return path
            raise HTTPException(404, "Аудиофайл ещё не загружен.")

        # Artist tracks are fetched on first play and kept outside the Likes archive.
        with self.media_lock("audio", track_id):
            with self.archive.connect() as con:
                remote = con.execute(
                    "SELECT * FROM artist_tracks WHERE id=?", (track_id,)
                ).fetchone()
            if not remote:
                raise HTTPException(404, "Аудиофайл не найден.")
            path = safe_file(self.artist_audio, remote["audio_file"])
            if path:
                return path
            try:
                with self.audio_slots:
                    name, _ = self.provider.download(dict(remote), None, self.artist_audio)
                path = safe_file(self.artist_audio, name)
                if not path:
                    raise ValueError("Missing audio file")
                with self.archive.connect() as con:
                    con.execute(
                        "UPDATE artist_tracks SET audio_file=? WHERE id=?", (name, track_id)
                    )
                return path
            except Exception as exc:
                raise HTTPException(502, "Не удалось загрузить аудио SoundCloud.") from exc

    def artwork_path(self, track_id):
        with self.archive.connect() as con:
            row = con.execute("SELECT artwork_file FROM tracks WHERE id=?", (track_id,)).fetchone()
            path = safe_file(self.archive.artwork, row["artwork_file"]) if row else None
            if path is not None:
                return path
            remote = con.execute(
                "SELECT artwork_url FROM artist_tracks WHERE id=?", (track_id,)
            ).fetchone()
        if remote and remote["artwork_url"] and track_id.isascii() and track_id.isdigit():
            with self.media_lock("artwork", track_id):
                for ext in ("jpg", "png", "webp"):
                    path = safe_file(self.artist_artwork, f"{track_id}.{ext}")
                    if path:
                        break
                if path is None:
                    with self.artwork_slots:
                        name = self.provider.artwork(
                            remote["artwork_url"], track_id, self.artist_artwork
                        )
                    path = safe_file(self.artist_artwork, name)
        if path is None:
            raise HTTPException(404, "Обложка не найдена.")
        return path
