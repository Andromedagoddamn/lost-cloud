"""Range requests for original audio, equalized audio and artwork."""

import hashlib
import subprocess
from collections import OrderedDict
from concurrent.futures import Future
from contextlib import suppress
from threading import Lock, Semaphore

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import FileResponse, Response

from ..equalizer import EqualizedAudio, WarmupBusy, parse_gains
from ..media import atomic_write

LEVELS_PER_BUCKET = 128


def amplitude_envelope(path):
    # Rectify before downsampling so low sample rates retain the music's dynamics.
    return subprocess.check_output(
        [
            "ffmpeg",
            "-nostdin",
            "-v",
            "error",
            "-i",
            str(path),
            "-vn",
            "-af",
            "aformat=channel_layouts=mono,aeval=abs(val(0)),lowpass=f=10,aresample=25",
            "-f",
            "s8",
            "pipe:1",
        ],
        stderr=subprocess.DEVNULL,
        timeout=60,
    )


class AmplitudeCache:
    def __init__(self, directory):
        self.directory = directory
        self.entries = OrderedDict()
        self.pending = {}
        self.lock = Lock()
        self.analysis_slots = Semaphore(2)

    def get(self, path):
        info = path.stat()
        identity = (1, path.name, info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns)
        key = hashlib.sha256(repr(identity).encode()).hexdigest()
        with self.lock:
            if key in self.entries:
                self.entries.move_to_end(key)
                return self.entries[key]
            pending = self.pending.get(key)
            if pending is None:
                job = self.pending[key] = Future()
        if pending is not None:
            return pending.result()

        try:
            levels = self._load(path, key)
        except BaseException as exc:
            job.set_exception(exc)
            raise
        else:
            with self.lock:
                self.entries[key] = levels
                if len(self.entries) > 64:
                    self.entries.popitem(last=False)
            job.set_result(levels)
            return levels
        finally:
            with self.lock:
                del self.pending[key]

    def _load(self, path, key):
        # Bound cleanup to one of 256 buckets instead of scanning the entire archive.
        target = self.directory / key[:2] / (key + ".bin")
        with suppress(OSError):
            return target.read_bytes()
        with self.analysis_slots:
            levels = amplitude_envelope(path)

        # A read-only or full cache must not prevent playback visualization.
        with suppress(OSError):
            target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            atomic_write(target, levels)
            others = [p for p in target.parent.glob("*.bin") if p != target]
            if len(others) >= LEVELS_PER_BUCKET:
                others.sort(key=lambda p: p.stat().st_atime_ns)
                for stale in others[: len(others) - LEVELS_PER_BUCKET + 1]:
                    stale.unlink(missing_ok=True)
        return levels


def media_routes(archive, media):
    router = APIRouter()
    equalizer = EqualizedAudio(archive.data / "equalized-audio")

    @router.get("/api/audio/{track_id}")
    @router.head("/api/audio/{track_id}", include_in_schema=False)
    def get_audio(
        request: Request,
        track_id: str,
        eq: str | None = Query(None, max_length=19),
        warm: bool = False,
    ):
        path = media.audio_path(track_id, allow_download=request.method != "HEAD")
        if eq is not None:
            try:
                gains = parse_gains(eq)
            except ValueError as exc:
                raise HTTPException(
                    422, "Задайте пять значений эквалайзера от −12 до +12 дБ."
                ) from exc
            if any(gains):
                try:
                    prepare = (
                        equalizer.warm if warm and request.method == "HEAD" else equalizer.render
                    )
                    path = prepare(path, gains)
                except WarmupBusy as exc:
                    raise HTTPException(503, "Предзагрузка занята.") from exc
                except (OSError, subprocess.SubprocessError) as exc:
                    raise HTTPException(503, "Не удалось обработать трек на Honor.") from exc
                return FileResponse(
                    path, media_type="audio/mp4", headers={"Cache-Control": "no-cache"}
                )
        return FileResponse(path, headers={"Accept-Ranges": "bytes"})

    envelopes = AmplitudeCache(archive.data / "levels")

    @router.get("/api/levels/{track_id}")
    def get_levels(track_id: str):
        path = media.audio_path(track_id, allow_download=False)
        try:
            levels = envelopes.get(path)
        except (OSError, subprocess.SubprocessError) as exc:
            raise HTTPException(503, "Не удалось измерить громкость.") from exc
        return Response(
            levels,
            media_type="application/octet-stream",
            headers={"Cache-Control": "private, max-age=86400"},
        )

    @router.get("/api/artwork/{track_id}")
    def get_artwork(track_id: str):
        return FileResponse(media.artwork_path(track_id))

    return router
