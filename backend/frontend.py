"""SPA hosting, with API paths excluded from the HTML fallback."""

from pathlib import Path

from fastapi import HTTPException
from fastapi.responses import FileResponse
from starlette.staticfiles import StaticFiles


class SPAStaticFiles(StaticFiles):
    async def get_response(self, path, scope):
        if path == "api" or path.startswith("api/"):
            raise HTTPException(404, "Not found")
        headers = {"Cache-Control": "no-store"}
        try:
            response = await super().get_response(path, scope)
            if response.status_code != 404:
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
