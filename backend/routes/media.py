"""Range requests for original audio, equalized audio and artwork."""

import subprocess
from functools import lru_cache
from threading import Semaphore

from fastapi import APIRouter, HTTPException, Query, Request
from fastapi.responses import FileResponse, Response

from ..equalizer import EqualizedAudio, WarmupBusy, parse_gains
from ..media import MediaFiles


@lru_cache(maxsize=64)
def amplitude_envelope(path, mtime_ns):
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


def media_routes(archive, provider_module):
    router = APIRouter()
    equalizer = EqualizedAudio(archive.data / "equalized-audio")
    media = MediaFiles(archive, provider_module)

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
                    raise HTTPException(503, "Не удалось обработать трек на сервере.") from exc
                return FileResponse(
                    path, media_type="audio/mp4", headers={"Cache-Control": "no-cache"}
                )
        return FileResponse(path, headers={"Accept-Ranges": "bytes"})

    analysis_slots = Semaphore(2)

    @router.get("/api/levels/{track_id}")
    def get_levels(track_id: str):
        path = media.audio_path(track_id, allow_download=False)
        with analysis_slots:
            try:
                levels = amplitude_envelope(path, path.stat().st_mtime_ns)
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
