"""Single-owner SoundCloud authorization and read-only account views."""

import base64
import hashlib
import json
import os
import re
import secrets
import time
from concurrent.futures import Future, ThreadPoolExecutor
from threading import RLock
from urllib.parse import urlencode, urlsplit

import requests
from fastapi import APIRouter, HTTPException, Request, Response
from fastapi.responses import HTMLResponse, RedirectResponse

from .. import provider
from ..desktop import Desktop
from .settings import canonical_profile_url

SECURE = "https://secure.soundcloud.com"
API = "https://api.soundcloud.com"
CALLBACK = "/api/soundcloud/callback"
HEADERS = {"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"}
RECONNECT = "Подключите SoundCloud заново."
UNAVAILABLE = "Не удалось связаться с SoundCloud. Повторите позже."
LIBRARY_PATHS = {
    "/me/likes/tracks": "Понравившиеся треки",
    "/me/playlists": "Мои плейлисты",
    "/me/likes/system-playlists": "Любимые станции",
    "/me/tracks": "Мои загрузки",
    "/me/likes/playlists": "Любимые плейлисты",
}


def request_json(method, url, **kwargs):
    try:
        result = provider.HTTP.request(
            method, url, timeout=(4, 10), allow_redirects=False, **kwargs
        )
        if result.status_code == 401:
            raise HTTPException(401, RECONNECT)
        if result.status_code == 400 and result.json().get("error") == "invalid_grant":
            raise HTTPException(401, RECONNECT)
        if result.status_code != 200:
            raise HTTPException(502, UNAVAILABLE)
        return result.json()
    except (requests.RequestException, ValueError, AttributeError):
        raise HTTPException(502, UNAVAILABLE) from None


class SoundCloud:
    def __init__(self, archive):
        self.archive = archive
        self.client = os.getenv("LOSTCLOUD_SC_CLIENT_ID")
        self.secret = os.getenv("LOSTCLOUD_SC_CLIENT_SECRET")
        self.redirect = os.getenv("LOSTCLOUD_SC_REDIRECT_URI", "")
        uri = urlsplit(self.redirect)
        self.configured = bool(
            self.client
            and self.secret
            and uri.hostname
            and uri.path == CALLBACK
            and not (uri.username or uri.query or uri.fragment)
            and (
                uri.scheme == "https"
                or (uri.scheme == "http" and uri.hostname in ("localhost", "127.0.0.1"))
            )
        )
        desktop = os.getenv("LOSTCLOUD_SC_DESKTOP")
        self.desktop = Desktop(desktop) if desktop and not self.configured else None
        self.lock = RLock()
        self.pending = {}
        self.cache = None
        self.inflight = None

    def status(self, cfg):
        if self.desktop:
            return {
                "soundcloud_auth": self.desktop.snapshot().get("state", "public_only"),
                "soundcloud_configured": True,
                "soundcloud_username": None,
                "soundcloud_auth_source": "desktop",
            }
        session = json.loads(cfg.get("sc_session", "{}"))
        state = "public_only"
        if session:
            state = "connected" if self.configured and session.get("refresh_token") else "expired"
        return {
            "soundcloud_auth": state,
            "soundcloud_configured": self.configured,
            "soundcloud_username": session.get("username"),
            "soundcloud_auth_source": "oauth" if self.configured else "none",
        }

    def load(self):
        with self.archive.connect() as con:
            row = con.execute("SELECT value FROM settings WHERE key='sc_session'").fetchone()
        return json.loads(row[0]) if row else {}

    def save(self, session, profile=None):
        with self.archive.connect() as con:
            con.execute(
                "INSERT OR REPLACE INTO settings VALUES ('sc_session', ?)", (json.dumps(session),)
            )
            if profile:
                con.execute("INSERT OR IGNORE INTO settings VALUES ('profile_url', ?)", (profile,))

        # A disconnect, reconnect or token rotation retires any prior fetch.
        self.cache = self.inflight = None

    def exchange(self, **params):
        data = request_json(
            "POST",
            SECURE + "/oauth/token",
            data={"client_id": self.client, "client_secret": self.secret, **params},
        )
        if (
            not isinstance(data, dict)
            or not all(
                isinstance(data.get(k), str) and data[k] for k in ("access_token", "refresh_token")
            )
            or not isinstance(data.get("expires_in"), (int, float))
        ):
            raise HTTPException(502, UNAVAILABLE)
        return {
            "access_token": data["access_token"],
            "refresh_token": data["refresh_token"],
            "expires": time.time() + data["expires_in"],
        }

    def refresh(self, session):
        try:
            session.update(
                self.exchange(grant_type="refresh_token", refresh_token=session["refresh_token"])
            )
        except HTTPException as exc:
            if exc.status_code == 401:
                self.save({"username": session.get("username")})
            raise
        self.save(session)

    def get(self, session, path):
        return request_json(
            "GET", API + path, headers={"Authorization": "OAuth " + session["access_token"]}
        )

    def active_session(self, force=False):
        session = self.load()
        if not self.configured or not session.get("refresh_token"):
            raise HTTPException(401, RECONNECT)
        refreshed = force or session["expires"] <= time.time() + 60
        if refreshed:
            self.refresh(session)
        return session, refreshed

    def refresh_session(self):
        session, _ = self.active_session(force=True)
        try:
            self.get(session, "/me")
        except HTTPException as exc:
            if exc.status_code == 401:
                self.save({"username": session.get("username")})
            raise

    def library(self):
        with self.lock:
            flight = self.inflight
            if flight is None:
                session, refreshed = self.active_session()
                if self.cache and self.cache[0] > time.time():
                    return self.cache[1]
                self.inflight = job = Future()
        if flight is not None:
            return flight.result()

        try:
            result = self.fetch_library(session, refreshed, job)
            with self.lock:
                if self.inflight is not job:
                    raise HTTPException(401, RECONNECT)
                self.cache = (time.time() + 300, result)
                job.set_result(result)
            return result
        except BaseException as exc:
            job.set_exception(exc)
            raise
        finally:
            with self.lock:
                if self.inflight is job:
                    self.inflight = None

    def fetch_library(self, session, refreshed, job):
        def fetch(path):
            try:
                page = self.get(session, path + "?limit=20&linked_partitioning=true")
            except HTTPException as exc:
                return exc
            return page.get("collection") if isinstance(page, dict) else page

        def pages(paths):
            nonlocal refreshed
            pending = list(paths)
            results = {}
            while pending:
                # Finish the entire wave before rotating the shared token.
                results.update(zip(pending, pool.map(fetch, pending)))
                pending = [
                    path
                    for path in pending
                    if isinstance(results[path], HTTPException) and results[path].status_code == 401
                ]
                with self.lock:
                    if self.inflight is not job:
                        raise HTTPException(401, RECONNECT)
                    if pending:
                        if refreshed:
                            self.save({"username": session.get("username")})
                            raise HTTPException(401, RECONNECT)
                        self.refresh(session)
                        self.inflight = job
                        refreshed = True
            return results

        items = []
        paths = list(LIBRARY_PATHS.items())
        with ThreadPoolExecutor(max_workers=len(paths)) as pool:
            results = pages(LIBRARY_PATHS)
            if not any(isinstance(rows, list) for rows in results.values()):
                raise HTTPException(502, UNAVAILABLE)
            for path, title in paths:
                rows = results[path]
                if not isinstance(rows, list):
                    continue
                entries = []
                for row in rows:
                    if not isinstance(row, dict):
                        continue
                    url = row.get("permalink_url")
                    if not isinstance(url, str) or not re.fullmatch(
                        r"https://(?:www\.)?soundcloud\.com/[\w./%:-]+", url
                    ):
                        continue
                    entries.append({"title": row.get("title") or title, "url": url})
                    if path == "/me/likes/tracks" and len(entries) == 1:
                        urn = row.get("urn") or f"soundcloud:tracks:{row.get('id')}"
                        if re.fullmatch(r"soundcloud:tracks:\d+", str(urn)):
                            related = f"/tracks/{urn}/related"
                            results.update(pages([related]))
                            paths.append((related, f"Похожие на «{entries[0]['title']}»"))
                if entries:
                    items.append({"title": title, "entries": entries})
        return {"items": items}


def soundcloud_routes(sc):
    router = APIRouter(prefix="/api/soundcloud")

    @router.get("/connect")
    def connect(request: Request, ios: bool = False):
        if sc.desktop:
            return HTMLResponse(
                '<meta name="viewport" content="width=device-width,initial-scale=1">'
                '<main lang="ru" style="font:18px system-ui;margin:10vw">'
                "<h2>Вход на компьютере с LostCloud</h2>"
                "<p>Войдите в SoundCloud в отдельном окне Chromium на сервере. "
                "Оставьте окно открытым и вернитесь в приложение через минуту.</p>"
                "<p>Если окно закрыто, запустите на сервере "
                "<code>systemctl --user start lostcloud-soundcloud</code>.</p>"
                '<a href="/">Открыть LostCloud</a></main>',
                headers=HEADERS,
            )
        if not sc.configured:
            raise HTTPException(503, "Настройте подключение SoundCloud на сервере.")
        uri = urlsplit(sc.redirect)
        if request.url.netloc.lower() != uri.netloc.lower():
            return RedirectResponse(
                f"{uri.scheme}://{uri.netloc}/api/soundcloud/connect" + ("?ios=1" if ios else "")
            )
        state, verifier = secrets.token_urlsafe(32), secrets.token_urlsafe(64)
        with sc.lock:
            sc.pending = {k: v for k, v in sc.pending.items() if v[0] > time.time()}
            if len(sc.pending) >= 64:
                raise HTTPException(429, "Повторите позже.")
            sc.pending[state] = (time.time() + 600, verifier, ios)
        challenge = (
            base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
            .decode()
            .rstrip("=")
        )
        response = RedirectResponse(
            SECURE
            + "/authorize?"
            + urlencode(
                {
                    "client_id": sc.client,
                    "redirect_uri": sc.redirect,
                    "response_type": "code",
                    "display": "popup",
                    "state": state,
                    "code_challenge": challenge,
                    "code_challenge_method": "S256",
                }
            ),
            headers=HEADERS,
        )
        response.set_cookie(
            "sc_state",
            state,
            max_age=600,
            path=CALLBACK,
            httponly=True,
            secure=uri.scheme == "https",
            samesite="lax",
        )
        return response

    @router.get("/callback")
    def callback(request: Request, state: str = "", code: str = ""):
        if not state or state != request.cookies.get("sc_state"):
            raise HTTPException(400, "Начните подключение заново.")
        with sc.lock:
            expires, verifier, ios = sc.pending.pop(state, (0, None, False))
            if ios and not code and expires > time.time():
                return RedirectResponse("lostcloud-auth://soundcloud/cancelled", headers=HEADERS)
            if not code or expires <= time.time():
                raise HTTPException(400, "Вход отменён или время ожидания истекло.")
            session = sc.exchange(
                grant_type="authorization_code",
                code=code,
                redirect_uri=sc.redirect,
                code_verifier=verifier,
            )
            user = sc.get(session, "/me")
            if not isinstance(user, dict) or not user.get("permalink_url"):
                raise HTTPException(502, UNAVAILABLE)
            profile = canonical_profile_url(user["permalink_url"])
            session["username"] = user.get("username") or profile.split("/")[-1]
            sc.save(session, profile)
            sc.pending.clear()
        response = HTMLResponse(
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<main lang="ru" style="font:18px system-ui;margin:10vw"><h2>SoundCloud подключён</h2>'
            'Можно вернуться в LostCloud.<p><a href="/">Открыть веб-версию</a></p></main>',
            headers=HEADERS,
        )
        if ios:
            response = RedirectResponse("lostcloud-auth://soundcloud/complete", headers=HEADERS)
        response.delete_cookie("sc_state", path=CALLBACK)
        return response

    @router.get("/library")
    def library(response: Response):
        response.headers.update(HEADERS)
        return sc.desktop.library() if sc.desktop else sc.library()

    @router.post("/refresh-session")
    @router.post("/disconnect")
    def change(request: Request):
        if request.headers.get("X-LostCloud") != "1":
            raise HTTPException(403, "Недопустимый запрос.")
        with sc.lock:
            if sc.desktop:
                if request.url.path.endswith("/disconnect"):
                    sc.desktop.send("stop")
                else:
                    if sc.desktop.snapshot().get("state") != "connected":
                        raise HTTPException(401, "Войдите в SoundCloud на сервере.")
                    sc.desktop.send("refresh")
                return {"ok": True}
            if request.url.path.endswith("/disconnect"):
                sc.pending.clear()
                sc.save({})
            else:
                sc.refresh_session()
        return {"ok": True}

    return router
