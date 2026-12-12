"""Application composition. Run with uvicorn backend.app:app."""

from fastapi import FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse

from . import provider
from .frontend import mount_frontend
from .media import MediaFiles
from .read_cache import ReadCache
from .routes.artists import artist_routes
from .routes.library import library_routes
from .routes.listening import listening_routes
from .routes.media import media_routes
from .routes.search import search_routes
from .routes.settings import settings_routes
from .routes.sync import sync_routes
from .storage import Archive
from .sync import SyncService


def create_app(data_dir=None, provider_module=provider):
    archive = Archive(data_dir)
    sync = SyncService(archive, provider_module)
    media = MediaFiles(archive, provider_module)
    reads = ReadCache(archive.db_path)
    app = FastAPI(title="LostCloud", lifespan=reads.lifespan)

    @app.exception_handler(RequestValidationError)
    async def validation_error(request, exc):
        # Pydantic errors may contain the complete input, including a token.
        return JSONResponse(status_code=422, content={"detail": "Некорректные данные запроса."})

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
