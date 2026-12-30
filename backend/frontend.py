"""SPA hosting, with API paths excluded from the HTML fallback."""

import re
from pathlib import Path

from fastapi.responses import FileResponse
from starlette.datastructures import Headers
from starlette.exceptions import HTTPException
from starlette.staticfiles import StaticFiles

from .http_encoding import accepts_gzip

HASHED_ASSET = re.compile(
    r"assets/[^/]+-[A-Za-z0-9_-]{8}\.(?:js|css|woff2?|ttf|svg|png|jpe?g|webp|avif|gif|wasm)"
)
IMMUTABLE = "public, max-age=31536000, immutable"


class SPAStaticFiles(StaticFiles):
    async def get_response(self, path, scope):
        if path == "api" or path.startswith("api/"):
            raise HTTPException(404, "Not found")
        cache_control = IMMUTABLE if HASHED_ASSET.fullmatch(path) else "no-store"
        bundle = path.startswith("assets/") and path.endswith((".css", ".js"))
        if bundle:
            request = Headers(scope=scope)
            if "range" not in request and accepts_gzip(request.get("accept-encoding", "")):
                try:
                    compressed = await super().get_response(path + ".gz", scope)
                except HTTPException as exc:
                    if exc.status_code != 404:
                        raise
                else:
                    if compressed.status_code in (200, 304):
                        compressed.headers["Content-Type"] = (
                            "text/css" if path.endswith(".css") else "text/javascript"
                        )
                        compressed.headers["Content-Encoding"] = "gzip"
                        compressed.headers["Vary"] = "Accept-Encoding"
                        compressed.headers["Cache-Control"] = cache_control
                        return compressed
        try:
            response = await super().get_response(path, scope)
            if response.status_code != 404:
                if bundle:
                    response.headers["Vary"] = "Accept-Encoding"
                response.headers["Cache-Control"] = cache_control
                return response
        except Exception as exc:
            if getattr(exc, "status_code", None) != 404:
                raise
        return FileResponse(
            Path(self.directory) / "index.html", headers={"Cache-Control": "no-store"}
        )


def mount_frontend(app):
    dist = Path(__file__).resolve().parent.parent / "frontend" / "dist"
    if dist.is_dir():
        app.mount("/", SPAStaticFiles(directory=dist, html=True), name="frontend")
