"""SoundCloud access through yt-dlp's supported Python interface."""

import re
from datetime import datetime, timezone
from http.cookiejar import DefaultCookiePolicy
from pathlib import Path
from urllib.parse import urlparse

import requests
from requests.adapters import HTTPAdapter
from yt_dlp import YoutubeDL
from yt_dlp.extractor.soundcloud import SoundcloudUserIE
from yt_dlp.networking.exceptions import HTTPError
from yt_dlp.utils import unified_timestamp

from .media import atomic_write

# Configure once. Only the adapter's connection pool is shared mutable state:
# headers/auth are per request and response cookies must never cross requests.
HTTP = requests.Session()
HTTP.cookies.set_policy(DefaultCookiePolicy(allowed_domains=()))
HTTP.mount("https://", HTTPAdapter(pool_connections=16, pool_maxsize=32))
PROBE_BATCH_SIZE = 50

API_V2 = "https://api-v2.soundcloud.com/"
WEB_CLIENT_ID = "QhVEWrrJKvW4uSU5u5EoI0FTXYUGzy5k"
WEB_USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Safari/605.1.15"
)


class ProviderError(Exception):
    pass


class QuietLogger:
    def __init__(self):
        self.invalid_token = False

    def debug(self, message):
        pass

    def warning(self, message):
        if "authorization token is invalid" in message.lower():
            self.invalid_token = True

    def check_token(self):
        if self.invalid_token:
            raise ProviderError("Токен SoundCloud недействителен или истёк.")

    def error(self, message):
        pass


def options(token):
    logger = QuietLogger()
    opts = {
        "quiet": True,
        "logger": logger,
        "noplaylist": False,
        "ignoreerrors": False,
        "socket_timeout": 25,
        "retries": 2,
    }
    if token:
        opts.update(username="oauth", password=token)
    return opts, logger


def like_timestamp(value):
    if not isinstance(value, str):
        return None
    try:
        date = datetime.fromisoformat(value)
    except ValueError:
        return None
    return date.astimezone(timezone.utc).isoformat(timespec="microseconds") if date.tzinfo else None


class SoundcloudLikes(SoundcloudUserIE):
    def __init__(self, downloader):
        super().__init__(downloader)
        self._HEADERS = {}
        self.page_metadata = {}

    def _call_api(self, url, *args, **kwargs):
        response = super()._call_api(url, *args, **kwargs)
        if isinstance(response, dict) and isinstance(response.get("collection"), list):
            # yt-dlp drops the like wrapper when it yields the track URL.
            self.page_metadata = {
                str(track["id"]): {
                    "liked_at": like_timestamp(item.get("created_at")),
                    "released_at": unified_timestamp(track.get("release_date"))
                    or unified_timestamp(track.get("published_at"))
                    or unified_timestamp(track.get("created_at")),
                }
                for item in response["collection"]
                if (track := item.get("track")) and "id" in track
            }
        return response

    def _entries(self, url, playlist_id):
        for entry in super()._entries(url, playlist_id):
            if entry:
                metadata = self.page_metadata.get(str(entry.get("id")), {})
                entry["liked_at"] = metadata.get("liked_at")
                entry["released_at"] = metadata.get("released_at")
            yield entry


def likes(profile_url, token):
    opts, logger = options(token)
    with YoutubeDL(opts) as ydl:
        result = SoundcloudLikes(ydl).extract(profile_url.rstrip("/") + "/likes")
        for entry in result.get("entries", []):
            logger.check_token()
            if entry and "/sets/" in str(entry.get("url", "")):
                continue
            if (
                not entry
                or not re.fullmatch(r"\d+", str(entry.get("id", "")))
                or not entry.get("url")
            ):
                raise ProviderError(
                    "Список лайков получен не полностью; проверка пропавших треков отложена."
                )
            ident = str(entry["id"])
            yield {
                "id": ident,
                "title": entry.get("title") or "Без названия",
                "artist": entry.get("artist")
                or entry.get("uploader")
                or entry.get("channel")
                or "Неизвестный исполнитель",
                "duration": entry.get("duration"),
                "artwork_source": entry.get("thumbnail"),
                "liked_at": entry.get("liked_at"),
                "released_at": entry.get("released_at"),
                "permalink_url": entry.get("webpage_url")
                or entry.get("url")
                or f"https://api.soundcloud.com/tracks/{ident}",
            }
        logger.check_token()


def download(track, token, audio_dir):
    opts, logger = options(token)
    opts.update(
        noplaylist=True,
        format="bestaudio/best",
        outtmpl=str(Path(audio_dir) / (track["id"] + ".%(ext)s")),
        restrictfilenames=True,
        overwrites=False,
        concurrent_fragment_downloads=4,
    )
    with YoutubeDL(opts) as ydl:
        info = ydl.extract_info(track["permalink_url"], download=True)
        logger.check_token()
        if not info:
            raise ProviderError("Не удалось скачать трек.")
        # The path comes from yt-dlp's resolved extension, never a user-supplied title.
        path = Path(ydl.prepare_filename(info))
        if not path.is_file() or path.parent.resolve() != Path(audio_dir).resolve():
            raise ProviderError("Не удалось сохранить аудиофайл.")
        return path.name, {
            "title": info.get("title") or track["title"],
            "artist": info.get("artist")
            or info.get("uploader")
            or info.get("channel")
            or track["artist"],
            "duration": info.get("duration"),
            "released_at": info.get("release_timestamp")
            or track.get("released_at")
            or info.get("timestamp"),
            "artwork_source": info.get("thumbnail"),
            "permalink_url": info.get("webpage_url") or track["permalink_url"],
        }


def probe(track, token):
    """Probe a previously archived track only after a complete likes enumeration.

    An HTTP 404/410 is definitive. Private content, network failures, throttling,
    and any extractor ambiguity must not be called unavailable.
    """
    opts, logger = options(token)
    opts.update(noplaylist=True, skip_download=True)
    try:
        with YoutubeDL(opts) as ydl:
            info = ydl.extract_info(track["permalink_url"], download=False)
            if logger.invalid_token or not info:
                return "unknown"
            return "unliked"
    except Exception as exc:
        pending, seen = [exc], set()
        while pending:
            current = pending.pop()
            if current is None or id(current) in seen:
                continue
            seen.add(id(current))
            if isinstance(current, HTTPError) and current.status in (404, 410):
                return "unavailable"
            pending.extend((getattr(current, "__cause__", None), getattr(current, "cause", None)))
            info = getattr(current, "exc_info", None)
            if isinstance(info, tuple) and len(info) > 1:
                pending.append(info[1])
        return "unknown"


def public_api(path, **params):
    return HTTP.get(
        API_V2 + path,
        headers={"Referer": "https://soundcloud.com/"},
        params={"client_id": WEB_CLIENT_ID, **params},
        timeout=(3, 7),
        allow_redirects=False,
    )


def probe_batch(ids):
    """Return only confirmed public tracks. Sync probes ambiguous IDs by permalink."""
    ids = list(dict.fromkeys(str(ident) for ident in ids if re.fullmatch(r"[0-9]+", str(ident))))
    found = {}
    for start in range(0, len(ids), PROBE_BATCH_SIZE):
        chunk = ids[start : start + PROBE_BATCH_SIZE]
        try:
            response = public_api("tracks", ids=",".join(chunk))
            if response.status_code != 200:
                continue
            rows = response.json()
        except (requests.RequestException, ValueError):
            continue
        if not isinstance(rows, list):
            continue
        for row in rows:
            if (
                isinstance(row, dict)
                and (ident := str(row.get("id"))) in chunk
                and row.get("kind", "track") == "track"
                and row.get("sharing", "public") == "public"
                and row.get("policy") not in ("BLOCK", "SNIP")
            ):
                found[ident] = "unliked"
    return found


def artwork(url, ident, artwork_dir):
    if not isinstance(url, str):
        return None
    try:
        parsed = urlparse(url)
        if (
            parsed.scheme != "https"
            or not parsed.hostname
            or not (parsed.hostname == "sndcdn.com" or parsed.hostname.endswith(".sndcdn.com"))
            or parsed.username is not None
            or parsed.port not in (None, 443)
            or "\\" in parsed.netloc
        ):
            return None
        with HTTP.get(
            url,
            headers={"User-Agent": "LostCloud/1.0"},
            timeout=(4, 15),
            allow_redirects=False,
            stream=True,
        ) as response:
            if response.status_code != 200:
                return None
            kind = response.headers.get("Content-Type", "").partition(";")[0].strip().lower()
            ext = {"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp"}.get(kind)
            if not ext:
                return None
            body = bytearray()
            for chunk in response.iter_content(64 * 1024):
                if len(body) + len(chunk) > 5 * 1024 * 1024:
                    return None
                body.extend(chunk)
            name = f"{ident}.{ext}"
            atomic_write(Path(artwork_dir) / name, body)
            return name
    except (OSError, ValueError, requests.RequestException):
        return None


def _valid_soundcloud_url(url):
    if not isinstance(url, str):
        return False
    parsed = urlparse(url)
    return (
        parsed.scheme == "https"
        and parsed.hostname in ("soundcloud.com", "www.soundcloud.com")
        and not parsed.username
        and not parsed.password
        and parsed.port is None
    )


def _valid_sndcdn_url(url):
    if not isinstance(url, str):
        return False
    parsed = urlparse(url)
    return (
        parsed.scheme == "https"
        and bool(parsed.hostname)
        and (parsed.hostname == "sndcdn.com" or parsed.hostname.endswith(".sndcdn.com"))
        and not parsed.username
        and not parsed.password
        and parsed.port is None
    )


def _fetch_artist_tracks(ie, ident, logger, user=None):
    if not isinstance(user, dict) or not {"username", "avatar_url", "permalink_url"} <= user.keys():
        user = ie._call_api(ie._API_V2_BASE + "users/" + ident, ident, headers=ie._HEADERS)
    if not isinstance(user, dict):
        raise ProviderError("Не удалось загрузить профиль исполнителя.")
    url = ie._API_V2_BASE + f"users/{ident}/tracks"
    query = {"limit": 200, "linked_partitioning": "1", "offset": 0}
    tracks = []
    while url:
        page = ie._call_api(url, ident, query=query, headers=ie._HEADERS)
        if not isinstance(page, dict):
            break
        for item in page.get("collection") or []:
            if not isinstance(item, dict):
                continue
            track_id = str(item.get("id", ""))
            permalink = item.get("permalink_url")
            if not track_id.isdigit() or not _valid_soundcloud_url(permalink):
                continue
            tracks.append(
                {
                    "id": track_id,
                    "title": item.get("title") or "Без названия",
                    "artist": user.get("username") or "Неизвестный исполнитель",
                    "duration": (item.get("duration") or 0) / 1000,
                    "artwork_url": item.get("artwork_url") or user.get("avatar_url"),
                    "permalink_url": permalink,
                    "released_at": unified_timestamp(item.get("release_date"))
                    or unified_timestamp(item.get("published_at"))
                    or unified_timestamp(item.get("created_at")),
                }
            )
        url = page.get("next_href")
        query = {}
    logger.check_token()
    tracks.sort(key=lambda item: item["released_at"] or 0, reverse=True)
    avatar = user.get("avatar_url")
    permalink = user.get("permalink_url")
    return {
        "id": ident,
        "name": user.get("username") or "Неизвестный исполнитель",
        "avatar_url": avatar if _valid_sndcdn_url(avatar) else None,
        "permalink_url": permalink if _valid_soundcloud_url(permalink) else None,
    }, tracks


def artist_tracks(track_url, token):
    """Resolve the track's uploader and list their public tracks, newest first."""
    opts, logger = options(token)
    with YoutubeDL(opts) as ydl:
        ie = SoundcloudUserIE(ydl)
        ie._HEADERS = {}
        ie.initialize()
        track = ie._call_api(ie._resolv_url(track_url), "track", headers=ie._HEADERS)
        user = track.get("user") or {}
        ident = str(user.get("id", ""))
        if not ident.isdigit():
            raise ProviderError("Не удалось определить исполнителя трека.")
        return _fetch_artist_tracks(ie, ident, logger, user=user)


def artist_tracks_by_id(artist_id, token):
    """Load a public SoundCloud artist profile and tracks by numeric user ID."""
    ident = str(artist_id)
    if not ident.isdigit():
        raise ProviderError("Некорректный идентификатор исполнителя.")
    opts, logger = options(token)
    with YoutubeDL(opts) as ydl:
        ie = SoundcloudUserIE(ydl)
        ie._HEADERS = {}
        ie.initialize()
        return _fetch_artist_tracks(ie, ident, logger)


def like_track(track_id, token, cookie=None):
    if not token:
        raise ProviderError("Для добавления трека в Likes нужен токен SoundCloud в настройках.")
    headers = {
        "Authorization": f"OAuth {token}",
        "Origin": "https://soundcloud.com",
        "Referer": "https://soundcloud.com/",
        "User-Agent": WEB_USER_AGENT,
    }
    if cookie:
        headers["Cookie"] = cookie
    params = {"client_id": WEB_CLIENT_ID, "app_version": "1795781941", "app_locale": "en"}
    with requests.Session() as session:
        try:
            me = session.get(API_V2 + "me", headers=headers, params=params, timeout=25)
            if me.status_code in (401, 403) and "datadome=" in me.text:
                raise ProviderError(
                    "SoundCloud запросил проверку браузера. Обнови страницу SoundCloud "
                    "в Safari и повтори лайк."
                )
            if not me.ok:
                raise ProviderError("Токен SoundCloud недействителен или истёк.")
            user_id = str(me.json().get("id") or "")
            if not user_id.isdigit():
                raise ProviderError("Не удалось определить пользователя SoundCloud.")
            response = session.put(
                f"{API_V2}users/{user_id}/track_likes/{track_id}",
                headers=headers,
                params=params,
                timeout=25,
            )
        except requests.RequestException as exc:
            raise ProviderError("Не удалось связаться с SoundCloud.") from exc
    if response.status_code in (401, 403) and "datadome" in response.text.lower():
        raise ProviderError(
            "SoundCloud запросил проверку браузера. Обнови страницу SoundCloud "
            "в Safari и повтори лайк."
        )
    if not response.ok:
        raise ProviderError(f"SoundCloud отклонил лайк (HTTP {response.status_code}).")
    return user_id


def search_tracks(query, offset, limit):
    """Search public tracks using a fixed SoundCloud API endpoint."""
    params = {"q": query, "offset": offset, "limit": limit, "linked_partitioning": "1"}
    response = public_api("search/tracks", **params)
    if response.status_code in (401, 403):
        # yt-dlp discovers a new client_id when the fixed web ID expires.
        opts, logger = options(None)
        with YoutubeDL(opts) as ydl:
            ie = SoundcloudUserIE(ydl)
            ie._HEADERS = {}
            ie.initialize()
            page = ie._call_api(
                ie._API_V2_BASE + "search/tracks", "search", query=params, headers=ie._HEADERS
            )
            logger.check_token()
    elif response.status_code == 200:
        page = response.json()
    else:
        raise ProviderError("Не удалось выполнить поиск SoundCloud.")
    if not isinstance(page, dict) or not isinstance(page.get("collection"), list):
        raise ProviderError("Некорректный ответ SoundCloud.")
    items = []
    for item in page["collection"]:
        if not isinstance(item, dict):
            continue
        ident = str(item.get("id", ""))
        url = item.get("permalink_url")
        if not ident.isdigit() or not isinstance(url, str):
            continue
        parsed = urlparse(url)
        if (
            parsed.scheme != "https"
            or parsed.hostname not in ("soundcloud.com", "www.soundcloud.com")
            or parsed.username
            or parsed.password
            or parsed.port
        ):
            continue
        user = item.get("user") if isinstance(item.get("user"), dict) else {}
        duration = item.get("duration")
        items.append(
            {
                "id": ident,
                "title": item.get("title") or "Без названия",
                "artist": user.get("username") or "Неизвестный исполнитель",
                "duration": duration / 1000
                if isinstance(duration, (int, float)) and duration >= 0
                else None,
                "artwork_url": item.get("artwork_url") or user.get("avatar_url"),
                "permalink_url": url,
                "released_at": unified_timestamp(item.get("release_date"))
                or unified_timestamp(item.get("published_at"))
                or unified_timestamp(item.get("created_at")),
            }
        )
    return items, bool(page.get("next_href"))


def search_artists(query, offset, limit):
    """Search public artist profiles using a fixed SoundCloud API endpoint."""
    params = {"q": query, "offset": offset, "limit": limit, "linked_partitioning": "1"}
    response = public_api("search/users", **params)
    if response.status_code in (401, 403):
        opts, logger = options(None)
        with YoutubeDL(opts) as ydl:
            ie = SoundcloudUserIE(ydl)
            ie._HEADERS = {}
            ie.initialize()
            page = ie._call_api(
                ie._API_V2_BASE + "search/users", "search", query=params, headers=ie._HEADERS
            )
            logger.check_token()
    elif response.status_code == 200:
        page = response.json()
    else:
        raise ProviderError("Не удалось выполнить поиск исполнителей SoundCloud.")
    if not isinstance(page, dict) or not isinstance(page.get("collection"), list):
        raise ProviderError("Некорректный ответ SoundCloud.")
    items = []
    for item in page["collection"]:
        if not isinstance(item, dict):
            continue
        ident = str(item.get("id", ""))
        url = item.get("permalink_url")
        if not ident.isdigit() or not _valid_soundcloud_url(url):
            continue
        avatar = item.get("avatar_url")
        track_count = item.get("track_count")
        followers_count = item.get("followers_count")
        items.append(
            {
                "id": ident,
                "name": item.get("username") or "Неизвестный исполнитель",
                "avatar_url": avatar if _valid_sndcdn_url(avatar) else None,
                "permalink_url": url,
                "track_count": track_count
                if isinstance(track_count, int)
                and not isinstance(track_count, bool)
                and track_count >= 0
                else None,
                "followers_count": followers_count
                if isinstance(followers_count, int)
                and not isinstance(followers_count, bool)
                and followers_count >= 0
                else None,
            }
        )
    return items, bool(page.get("next_href"))
