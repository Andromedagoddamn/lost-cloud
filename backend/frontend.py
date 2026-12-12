"""SPA hosting, with API paths excluded from the HTML fallback."""

from pathlib import Path

from fastapi.responses import FileResponse
from starlette.datastructures import Headers
from starlette.exceptions import HTTPException
from starlette.staticfiles import StaticFiles

from .http_encoding import accepts_gzip


class SPAStaticFiles(StaticFiles):
    async def get_response(self, path, scope):
        if path == "api" or path.startswith("api/"):
            raise HTTPException(404, "Not found")
        headers = {"Cache-Control": "no-store"}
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
                        return compressed
        try:
            response = await super().get_response(path, scope)
            if response.status_code != 404:
                if bundle:
                    response.headers["Vary"] = "Accept-Encoding"
                if path in (".", "index.html", "sw.js"):
                    response.headers.update(headers)
                return response
        except Exception as exc:
            if getattr(exc, "status_code", None) != 404:
                raise
        return FileResponse(Path(self.directory) / "index.html", headers=headers)


def mount_frontend(app):
    dist = Path(__file__).resolve().parent.parent / "frontend" / "dist"
    if dist.is_dir():
        app.mount("/", SPAStaticFiles(directory=dist, html=True), name="frontend")
