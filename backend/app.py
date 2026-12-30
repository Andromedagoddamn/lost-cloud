"""Application composition. Run with uvicorn backend.app:app."""

import asyncio
import logging
import os
from contextlib import asynccontextmanager
from threading import Event, Thread

from fastapi import FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from . import provider
from .frontend import mount_frontend
from .media import MediaFiles
from .read_cache import ReadCache
from .routes.artists import artist_routes
from .routes.discovery import discovery_routes
from .routes.library import library_routes
from .routes.listening import listening_routes
from .routes.media import media_routes
from .routes.recommendations import recommendation_routes
from .routes.search import search_routes
from .routes.settings import settings_routes
from .routes.soundcloud import SoundCloud, soundcloud_routes
from .routes.sync import sync_routes
from .storage import Archive
from .sync import SyncService


def refresh_likes(sync, stop):
    while not stop.is_set():
        try:
            delay = 300 if sync.refresh_likes_order(stop) else 5
        except Exception:
            logging.getLogger(__name__).warning("Could not refresh Likes order, retrying in 30s")
            delay = 30
        stop.wait(delay)


def create_app(data_dir=None, provider_module=provider):
    archive = Archive(data_dir)
    sync = SyncService(archive, provider_module)
    archive.soundcloud = SoundCloud(archive)
    media = MediaFiles(archive, provider_module)
    reads = ReadCache(archive.db_path)
    embed_likes = os.getenv("LOSTCLOUD_EMBED_LIKES_ORDER") == "1"

    @asynccontextmanager
    async def lifespan(app):
        async with reads.lifespan(app):
            sync.clear_interrupted_download()
            if not embed_likes:
                yield
                return
            stop = Event()
            thread = Thread(
                target=refresh_likes, args=(sync, stop), name="likes-order", daemon=True
            )
            thread.start()
            try:
                yield
            finally:
                stop.set()
                await asyncio.to_thread(thread.join)

    app = FastAPI(title="LostCloud", lifespan=lifespan)

    @app.exception_handler(RequestValidationError)
    async def validation_error(request, exc):
        # Pydantic errors may contain the complete input, including a token.
        return JSONResponse(status_code=422, content={"detail": "Некорректные данные запроса."})

    app.include_router(soundcloud_routes(archive.soundcloud))
    app.include_router(recommendation_routes(archive, reads))
    app.include_router(discovery_routes(archive))
    app.include_router(settings_routes(archive, sync))
    app.include_router(library_routes(archive, sync, reads))
    app.include_router(artist_routes(archive, sync))
    app.include_router(search_routes(archive, sync, media))
    app.include_router(listening_routes(archive, reads))
    app.include_router(media_routes(archive, media))
    app.include_router(sync_routes(archive, sync, reads))
    mount_frontend(app)
    return app


app = create_app()
