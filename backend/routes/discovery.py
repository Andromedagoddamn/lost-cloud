"""Public SoundCloud stations seeded from this archive. Never download audio on browse."""

import json
import re
import time
from concurrent.futures import Future, ThreadPoolExecutor
from threading import Lock
from urllib.parse import urlsplit

import requests
from fastapi import APIRouter, HTTPException, Query
from yt_dlp.utils import unified_timestamp

from .. import provider
from .settings import canonical_profile_url

PUBLIC_LINK = re.compile(r"https://soundcloud\.com/[\w-]+/(?:sets/)?[\w.%:-]+")
MEDIA = re.compile(r"https://[\w.-]+\.sndcdn\.com/[^\s]+")
TRACK = re.compile(r"https://soundcloud\.com/[\w-]+/[\w.%-]+")


def fetch(path, **params):
    response = provider.public_api(path, **params)
    if response.status_code != 200:
        raise ValueError("SoundCloud unavailable")
    return response.json()


def resolve(url):
    """Look up public metadata even when SoundCloud's resolve service is down."""
    try:
        return fetch("resolve", url=url)
    except (requests.RequestException, ValueError):
        # Both call sites validate the canonical HTTPS host and path. Do not follow
        # redirects or pass any account credentials to the public webpage.
        page = provider.HTTP.get(url, timeout=(3, 5), allow_redirects=False)
        if page.status_code != 200:
            raise ValueError("SoundCloud page unavailable") from None
        html = page.text
        match = re.search(r"window\.__sc_hydration\s*=\s*", html)
        if match:
            payload, _ = json.JSONDecoder().raw_decode(html, match.end())
            for entry in payload:
                data = entry.get("data") if isinstance(entry, dict) else None
                if isinstance(data, dict) and data.get("permalink_url") == url:
                    return data
        raise ValueError("No matching public metadata") from None


def image(value):
    return value if isinstance(value, str) and MEDIA.fullmatch(value) else None


def normalize(row):
    if not isinstance(row, dict) or row.get("kind") != "track":
        return None
    ident, url = str(row.get("id")), row.get("permalink_url")
    if not re.fullmatch(r"[0-9]+", ident) or not isinstance(url, str) or not TRACK.fullmatch(url):
        return None
    if row.get("sharing") == "private" or row.get("policy") in ("BLOCK", "SNIP"):
        return None
    user = row.get("user") or {}
    duration = row.get("duration")
    return {
        "id": ident,
        "title": row.get("title") or "Без названия",
        "artist": user.get("username") or "Неизвестный исполнитель",
        "duration": duration / 1000 if isinstance(duration, (int, float)) else None,
        "artwork_url": image(row.get("artwork_url")) or image(user.get("avatar_url")),
        "permalink_url": url,
        "released_at": unified_timestamp(row.get("release_date") or row.get("created_at")),
    }


def station(ident):
    try:
        page = fetch(f"stations/soundcloud:track-stations:{ident}/tracks", limit=30)
        return [item for row in page["collection"] if (item := normalize(row))]
    except (requests.RequestException, TypeError, KeyError, ValueError, AttributeError):
        return []


def register(archive, tracks):
    if not tracks:
        return
    with archive.connect() as con:
        con.executemany(
            """INSERT INTO artist_tracks
            (id,title,artist,duration,artwork_url,permalink_url,released_at)
            VALUES (:id,:title,:artist,:duration,:artwork_url,:permalink_url,:released_at)
            ON CONFLICT(id) DO UPDATE SET title=excluded.title, artist=excluded.artist,
                duration=excluded.duration, artwork_url=excluded.artwork_url,
                permalink_url=excluded.permalink_url, released_at=excluded.released_at
            WHERE artist_tracks.permalink_url != excluded.permalink_url
               OR artist_tracks.artwork_url IS NOT excluded.artwork_url""",
            tracks,
        )


def seeds(archive):
    with archive.connect() as con:
        rows = con.execute(
            """WITH recent AS (
            SELECT track_id, sum(seconds) AS plays FROM listening_events
            WHERE started_at >= date('now','-30 days') GROUP BY track_id)
            SELECT id, title, artist FROM tracks LEFT JOIN recent ON track_id=id
            WHERE id NOT GLOB '*[^0-9]*' AND id != '' AND availability != 'unavailable'
            AND permalink_url NOT LIKE '%/sets/%'
            ORDER BY plays DESC, added_at DESC, id DESC LIMIT 50"""
        ).fetchall()
    result = []
    for row in rows:
        if all(r["artist"] != row["artist"] for r in result):
            result.append(dict(row))
            if len(result) == 4:
                break
    return result


def public_url(url):
    clean = url.split("?", 1)[0].split("#", 1)[0].rstrip("/")
    if re.fullmatch(r"https://on\.soundcloud\.com/[a-zA-Z0-9_-]+", clean):
        try:
            # Never follow a short link to an arbitrary host.
            with provider.HTTP.get(
                clean, allow_redirects=False, stream=True, timeout=(3, 5)
            ) as res:
                clean = (
                    res.headers.get("Location", "").split("?", 1)[0].split("#", 1)[0].rstrip("/")
                )
        except requests.RequestException:
            raise HTTPException(502, "Не удалось открыть короткую ссылку.") from None
    clean = re.sub(r"^https://(?:m|www)\.soundcloud\.com/", "https://soundcloud.com/", clean)
    if not PUBLIC_LINK.fullmatch(clean) or ".." in urlsplit(clean).path:
        raise HTTPException(400, "Нужна публичная ссылка на трек или плейлист SoundCloud.")
    return clean


def known_tracks(archive, groups):
    ids = {track["id"] for group in groups for track in group}
    if not ids:
        return set()
    placeholders = ",".join("?" for _ in ids)
    with archive.connect() as con:
        rows = con.execute(
            f"""SELECT id FROM tracks WHERE id IN ({placeholders})
                UNION ALL SELECT id FROM deleted_tracks WHERE id IN ({placeholders})""",
            (*ids, *ids),
        )
        return {row[0] for row in rows}


def discovery_routes(archive):
    router = APIRouter(prefix="/api/discovery")
    lock = Lock()
    stations = {}
    pending = {}
    cached_profile = None

    def station_groups(ids):
        groups = {}
        waiting = {}
        due = {}
        with lock:
            now = time.monotonic()
            for old in stations.keys() - set(ids):
                del stations[old]
            for key in ids:
                expires, previous = stations.setdefault(key, (0, []))
                if expires > now:
                    groups[key] = previous
                elif key in pending:
                    waiting[key] = pending[key]
                else:
                    pending[key] = Future()
                    due[key] = previous

        # Claim all missing keys together. Publish only after the tracks are playable,
        # and wait for other requests' work outside the lock.
        if due:
            try:
                with ThreadPoolExecutor(max_workers=4) as pool:
                    refreshed = dict(zip(due, pool.map(station, due)))
                register(archive, [track for group in refreshed.values() for track in group])
            except BaseException as exc:
                with lock:
                    for key in due:
                        pending.pop(key).set_exception(exc)
                raise
            with lock:
                now = time.monotonic()
                for key, group in refreshed.items():
                    # Keep the last working mix through a temporary station outage.
                    groups[key] = group or due[key]
                    if key in stations:
                        stations[key] = (now + (900 if group else 60), groups[key])
                    pending.pop(key).set_result(groups[key])
        for key, future in waiting.items():
            groups[key] = future.result()
        return [groups[key] for key in ids]

    @router.get("/mixes")
    def mixes():
        base = seeds(archive)
        groups = station_groups([row["id"] for row in base])
        if not base:
            return {"items": []}
        if not any(groups):
            raise HTTPException(502, "Не удалось получить станции SoundCloud.")
        seen = known_tracks(archive, groups)
        items = []
        for source, group in zip(base, groups):
            tracks = []
            for item in group:
                if item["id"] not in seen:
                    seen.add(item["id"])
                    tracks.append(item)
                    if len(tracks) == 15:
                        break
            if tracks:
                items.append({"title": source["artist"], "seed": source["title"], "tracks": tracks})
        return {"items": items}

    @router.get("/profile")
    def profile():
        nonlocal cached_profile
        with archive.connect() as con:
            row = con.execute("SELECT value FROM settings WHERE key='profile_url'").fetchone()
        if not row:
            raise HTTPException(404, "Профиль не выбран.")
        url = canonical_profile_url(row[0])
        with lock:
            if cached_profile is not None:
                key, expires, result = cached_profile
                if key == url and expires > time.monotonic():
                    return {"url": row[0], **result}
        try:
            account = resolve(url)
            if account.get("kind") != "user":
                raise ValueError()
            result = {"name": account["username"], "avatar": image(account.get("avatar_url"))}
        except (requests.RequestException, ValueError, KeyError, TypeError, AttributeError):
            raise HTTPException(502, "Не удалось загрузить данные профиля.") from None
        with lock:
            cached_profile = (url, time.monotonic() + 300, result)
        return {"url": row[0], **result}

    @router.get("/open")
    def open_link(url: str = Query(max_length=1024)):
        url = public_url(url)
        with archive.connect() as con:
            existing = con.execute("SELECT id FROM tracks WHERE permalink_url=?", (url,)).fetchone()
        if existing:
            return {"items": [], "local_id": existing[0]}
        try:
            resource = resolve(url)
            raw = (
                resource.get("tracks")
                if resource.get("kind") in ("playlist", "system-playlist")
                else [resource]
            )
            rows = {}
            missing = []
            for entry in (raw or [])[:50]:
                ident = str(entry.get("id"))
                if item := normalize(entry):
                    rows[ident] = item
                elif "permalink_url" not in entry and re.fullmatch(r"[0-9]+", ident):
                    missing.append(ident)
            if missing:
                try:
                    details = fetch("tracks", ids=",".join(missing))
                except (requests.RequestException, ValueError):
                    # Preserve the tracks already included in the playlist.
                    details = []
                for entry in details:
                    if item := normalize(entry):
                        rows[item["id"]] = item
            tracks = list(
                {
                    str(x["id"]): rows[str(x["id"])]
                    for x in (raw or [])[:50]
                    if str(x.get("id")) in rows
                }.values()
            )
        except (requests.RequestException, ValueError, TypeError, AttributeError, KeyError):
            tracks = []
        if not tracks:
            raise HTTPException(404, "SoundCloud не предоставил публичные треки этой подборки.")
        register(archive, tracks)
        return {"items": tracks}

    return router
