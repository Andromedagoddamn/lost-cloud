"""Profile settings and token-preserving updates."""

import re
from typing import Any
from urllib.parse import urlparse

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel


class Settings(BaseModel):
    profile_url: str
    oauth_token: Any = None
    datadome_cookie: Any = None


def canonical_profile_url(value):
    try:
        parsed = urlparse(value.strip())
    except ValueError:
        raise HTTPException(400, "Некорректная ссылка на профиль SoundCloud.")
    slug = parsed.path.strip("/")
    try:
        valid_port = parsed.port is None
    except ValueError:
        valid_port = False
    if (
        parsed.scheme not in ("http", "https")
        or parsed.hostname not in ("soundcloud.com", "www.soundcloud.com", "m.soundcloud.com")
        or not re.fullmatch(r"[A-Za-z0-9_-]+", slug)
        or parsed.query
        or parsed.fragment
        or parsed.username
        or not valid_port
    ):
        raise HTTPException(
            400,
            "Укажите ссылку на профиль SoundCloud, например https://soundcloud.com/username",
        )
    return "https://soundcloud.com/" + slug


def settings_routes(archive, sync):
    router = APIRouter()
    db = archive.connect

    @router.put("/api/settings")
    def settings(body: Settings):
        canonical = canonical_profile_url(body.profile_url)
        if body.oauth_token is not None and not isinstance(body.oauth_token, str):
            raise HTTPException(400, "Токен должен быть строкой.")
        if body.datadome_cookie is not None and not isinstance(body.datadome_cookie, str):
            raise HTTPException(400, "Cookie должен быть строкой.")
        with sync.while_idle("Дождитесь завершения синхронизации перед сменой настроек."):
            with db() as con:
                con.execute(
                    "INSERT OR REPLACE INTO settings VALUES ('profile_url', ?)", (canonical,)
                )
                if body.oauth_token is not None:
                    con.execute(
                        "INSERT OR REPLACE INTO settings VALUES ('oauth_token', ?)",
                        (body.oauth_token.strip(),),
                    )
                if body.datadome_cookie is not None:
                    value = body.datadome_cookie.strip()
                    if value and not value.startswith("datadome="):
                        value = "datadome=" + value
                    con.execute(
                        "INSERT OR REPLACE INTO settings VALUES ('datadome_cookie', ?)",
                        (value,),
                    )
        return {"connected": True, "profile_url": canonical}

    return router
