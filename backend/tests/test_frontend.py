import gzip

from fastapi import FastAPI
from fastapi.testclient import TestClient

from backend.frontend import SPAStaticFiles


def test_precompressed_bundle_negotiation_and_fallback(tmp_path):
    js = tmp_path / "assets" / "app.js"
    js.parent.mkdir()
    content = b"export const track = 42;\n"
    js.write_bytes(content)
    sidecar = js.with_suffix(".js.gz")
    sidecar.write_bytes(gzip.compress(content, mtime=0))
    app = FastAPI()
    app.mount("/", SPAStaticFiles(directory=tmp_path, html=True))
    with TestClient(app) as client:
        url = "/assets/app.js"
        compressed = client.get(url, headers={"Accept-Encoding": "gzip"})
        assert compressed.content == content
        assert compressed.headers["content-encoding"] == "gzip"
        assert compressed.headers["content-type"] == "text/javascript"
        assert compressed.headers["vary"] == "Accept-Encoding"
        assert int(compressed.headers["content-length"]) == sidecar.stat().st_size
        etag = compressed.headers["etag"]
        conditional = client.get(url, headers={"Accept-Encoding": "gzip", "If-None-Match": etag})
        assert conditional.status_code == 304 and not conditional.content
        plain = client.get(url, headers={"Accept-Encoding": "gzip;q=0", "If-None-Match": etag})
        assert plain.status_code == 200 and plain.content == content
        assert "content-encoding" not in plain.headers
        partial = client.get(url, headers={"Accept-Encoding": "gzip", "Range": "bytes=0-5"})
        assert partial.status_code == 206 and partial.content == content[:6]
        sidecar.unlink()
        fallback = client.get(url, headers={"Accept-Encoding": "gzip"})
        assert fallback.content == content and "content-encoding" not in fallback.headers
