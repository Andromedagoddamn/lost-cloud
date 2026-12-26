"""Aggregate playback events from one SQLite snapshot."""

import calendar
import re
from datetime import date, datetime, timedelta, timezone
from urllib.parse import urlparse
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

HOURLY_METHOD = "start_hour"
UNKNOWN_ARTIST = "Неизвестный исполнитель"
SQL_BATCH_SIZE = 500
TIMEZONE_RE = re.compile(r"^[A-Za-z0-9_+\-]+(?:/[A-Za-z0-9_+\-]+)*$")
MONTH_RE = re.compile(r"^([0-9]{4})-(0[1-9]|1[0-2])$")
SOUNDCLOUD_HOSTS = frozenset({"soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"})
SOUNDCLOUD_RESERVED_SLUGS = frozenset(
    {
        "apps",
        "charts",
        "discover",
        "feed",
        "go",
        "imprint",
        "library",
        "messages",
        "mobile",
        "notifications",
        "pages",
        "people",
        "playlists",
        "popular",
        "pro",
        "search",
        "sets",
        "settings",
        "stations",
        "stream",
        "tags",
        "terms-of-use",
        "tracks",
        "upload",
        "users",
        "you",
    }
)


def parse_timezone(name: str) -> ZoneInfo:
    if not isinstance(name, str) or not (1 <= len(name) <= 64) or not TIMEZONE_RE.fullmatch(name):
        raise ValueError("Expected a valid IANA time zone name")
    try:
        return ZoneInfo(name)
    except (ZoneInfoNotFoundError, KeyError, ValueError) as exc:
        raise ValueError("Unknown IANA time zone name") from exc


def parse_month(value: str) -> tuple[int, int]:
    if not isinstance(value, str):
        raise ValueError("Expected month in YYYY-MM format")
    match = MONTH_RE.fullmatch(value)
    if not match:
        raise ValueError("Expected month in YYYY-MM format")
    year, month = int(match.group(1)), int(match.group(2))
    if year < 1:
        raise ValueError("Year out of range")
    return year, month


def _parse_event_dt(raw: str, tzinfo: ZoneInfo) -> datetime:
    dt = datetime.fromisoformat(raw)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(tzinfo)


def _soundcloud_artist_slug(permalink_url: str | None) -> str | None:
    if not isinstance(permalink_url, str) or not permalink_url:
        return None
    parsed = urlparse(permalink_url)
    if parsed.scheme not in ("http", "https"):
        return None
    host = (parsed.hostname or "").lower()
    if host not in SOUNDCLOUD_HOSTS:
        return None
    parts = [part for part in parsed.path.split("/") if part]
    if len(parts) < 2:
        return None
    slug = parts[0].strip().lower()
    if not slug or slug in SOUNDCLOUD_RESERVED_SLUGS:
        return None
    return slug


def _clean_artist_name(name: str | None) -> str | None:
    if not isinstance(name, str):
        return None
    cleaned = name.strip()
    if not cleaned or cleaned == UNKNOWN_ARTIST:
        return None
    return cleaned


def _normalized_artist_name(name: str) -> str:
    return " ".join(name.split()).casefold()


def _chunks(items: list[str], size: int = SQL_BATCH_SIZE):
    for index in range(0, len(items), size):
        yield items[index : index + size]


def _resolve_track_artists(con, track_stats: dict[str, dict]) -> tuple[list[dict], dict]:
    """Map each listened track_id to at most one artist without table-join duplication."""
    if not track_stats:
        return [], {"count": 0, "seconds": 0, "track_count": 0}

    track_ids = list(track_stats.keys())
    # Per track_id: [artist_name, permalink_slug]
    metadata: dict[str, list[str | None]] = {}

    for batch in _chunks(track_ids):
        placeholders = ",".join("?" for _ in batch)
        for row in con.execute(
            f"SELECT id, artist, permalink_url FROM tracks WHERE id IN ({placeholders})",
            batch,
        ):
            metadata[row["id"]] = [
                _clean_artist_name(row["artist"]),
                _soundcloud_artist_slug(row["permalink_url"]),
            ]

    need_artist_tracks = [
        tid for tid in track_ids if tid not in metadata or metadata[tid][0] is None or metadata[tid][1] is None
    ]
    for batch in _chunks(need_artist_tracks):
        placeholders = ",".join("?" for _ in batch)
        for row in con.execute(
            f"SELECT id, artist, permalink_url FROM artist_tracks WHERE id IN ({placeholders})",
            batch,
        ):
            tid = row["id"]
            name = _clean_artist_name(row["artist"])
            slug = _soundcloud_artist_slug(row["permalink_url"])
            existing = metadata.get(tid)
            if existing is None:
                metadata[tid] = [name, slug]
            else:
                if existing[0] is None and name is not None:
                    existing[0] = name
                if existing[1] is None and slug is not None:
                    existing[1] = slug

    need_run_tracks = [tid for tid in track_ids if tid not in metadata or metadata[tid][0] is None]
    for batch in _chunks(need_run_tracks):
        placeholders = ",".join("?" for _ in batch)
        for row in con.execute(
            f"""SELECT track_id, artist FROM run_tracks
                WHERE track_id IN ({placeholders})
                ORDER BY run_id DESC""",
            batch,
        ):
            tid = row["track_id"]
            existing = metadata.get(tid)
            if existing is not None and existing[0] is not None:
                continue
            name = _clean_artist_name(row["artist"])
            if name is None:
                continue
            if existing is None:
                metadata[tid] = [name, None]
            else:
                existing[0] = name

    # Track slugs that have at least one identified display name and unique name -> slug links.
    slugs_with_name: set[str] = set()
    name_to_slugs: dict[str, set[str]] = {}
    for tid in track_ids:
        entry = metadata.get(tid)
        if not entry:
            continue
        name, slug = entry
        if slug is not None and name is not None:
            slugs_with_name.add(slug)
            name_to_slugs.setdefault(_normalized_artist_name(name), set()).add(slug)

    artists: dict[str, dict] = {}
    unmatched = {"count": 0, "seconds": 0, "track_count": 0}

    for tid, stat in track_stats.items():
        entry = metadata.get(tid)
        name = entry[0] if entry else None
        slug = entry[1] if entry else None

        artist_id: str | None = None
        if slug is not None and (name is not None or slug in slugs_with_name):
            artist_id = f"soundcloud:{slug}"
        elif name is not None:
            norm = _normalized_artist_name(name)
            linked_slugs = name_to_slugs.get(norm)
            if linked_slugs and len(linked_slugs) == 1:
                artist_id = f"soundcloud:{next(iter(linked_slugs))}"
            else:
                artist_id = f"name:{norm}"

        if artist_id is None:
            unmatched["count"] += stat["count"]
            unmatched["seconds"] += stat["seconds"]
            unmatched["track_count"] += 1
            continue

        rank = (-stat["seconds"], -stat["count"], tid)
        bucket = artists.get(artist_id)
        if bucket is None:
            artists[artist_id] = {
                "artist_id": artist_id,
                "artist": name,
                "count": stat["count"],
                "seconds": stat["seconds"],
                "track_count": 1,
                "sample_track_id": tid,
                "_sample_rank": rank,
                "_name_rank": rank if name is not None else None,
            }
        else:
            bucket["count"] += stat["count"]
            bucket["seconds"] += stat["seconds"]
            bucket["track_count"] += 1
            if rank < bucket["_sample_rank"]:
                bucket["_sample_rank"] = rank
                bucket["sample_track_id"] = tid
            if name is not None and (bucket["_name_rank"] is None or rank < bucket["_name_rank"]):
                bucket["_name_rank"] = rank
                bucket["artist"] = name

    ordered = sorted(
        artists.values(),
        key=lambda item: (-item["seconds"], -item["count"], -item["track_count"], item["artist_id"]),
    )[:10]
    top_artists = [
        {
            "artist_id": item["artist_id"],
            "artist": item["artist"],
            "count": item["count"],
            "seconds": item["seconds"],
            "track_count": item["track_count"],
            "sample_track_id": item["sample_track_id"],
        }
        for item in ordered
    ]
    return top_artists, unmatched


def listening_statistics(con, days, today, *, month: str | None = None, tz: str = "UTC"):
    tzinfo = parse_timezone(tz)
    con.execute("BEGIN")  # Use one snapshot for all aggregates and artist lookups.

    earliest_raw = con.execute("SELECT min(started_at) FROM listening_events").fetchone()[0]
    first_event_date = _parse_event_dt(earliest_raw, tzinfo).date() if earliest_raw else None

    if month is not None:
        year, month_num = parse_month(month)
        start = date(year, month_num, 1)
        days_in_month = calendar.monthrange(year, month_num)[1]
        end = start + timedelta(days=days_in_month)
        scan_all = False
    elif days == "all":
        start = min(first_event_date, today) if first_event_date else today
        end = today + timedelta(days=1)
        scan_all = True
    else:
        start = today - timedelta(days=int(days) - 1)
        end = today + timedelta(days=1)
        scan_all = False

    if scan_all:
        rows = con.execute("SELECT track_id, started_at, seconds FROM listening_events")
    else:
        sql_start = (start - timedelta(days=2)).isoformat() if start > date(1, 1, 3) else None
        sql_end = (end + timedelta(days=2)).isoformat() if end < date(9999, 12, 29) else None
        if sql_start is not None and sql_end is not None:
            rows = con.execute(
                """SELECT track_id, started_at, seconds
                   FROM listening_events
                   WHERE started_at >= ? AND started_at < ?""",
                (sql_start, sql_end),
            )
        elif sql_start is not None:
            rows = con.execute(
                """SELECT track_id, started_at, seconds
                   FROM listening_events
                   WHERE started_at >= ?""",
                (sql_start,),
            )
        elif sql_end is not None:
            rows = con.execute(
                """SELECT track_id, started_at, seconds
                   FROM listening_events
                   WHERE started_at < ?""",
                (sql_end,),
            )
        else:
            rows = con.execute("SELECT track_id, started_at, seconds FROM listening_events")

    daily: dict[str, dict] = {}
    hourly = [{"hour": hour, "count": 0, "seconds": 0} for hour in range(24)]
    track_stats: dict[str, dict] = {}
    observed_earliest: date | None = None

    for row in rows:
        local_dt = _parse_event_dt(row["started_at"], tzinfo)
        local_date = local_dt.date()
        if scan_all:
            if observed_earliest is None or local_date < observed_earliest:
                observed_earliest = local_date
            if local_date >= end:
                continue
        elif not (start <= local_date < end):
            continue
        seconds = row["seconds"]
        day_key = local_date.isoformat()
        day_entry = daily.get(day_key)
        if day_entry is None:
            daily[day_key] = {"date": day_key, "count": 1, "seconds": seconds}
        else:
            day_entry["count"] += 1
            day_entry["seconds"] += seconds

        hour_entry = hourly[local_dt.hour]
        hour_entry["count"] += 1
        hour_entry["seconds"] += seconds

        track_id = row["track_id"]
        track_entry = track_stats.get(track_id)
        if track_entry is None:
            track_stats[track_id] = {"count": 1, "seconds": seconds}
        else:
            track_entry["count"] += 1
            track_entry["seconds"] += seconds

    if scan_all and observed_earliest is not None:
        first_event_date = observed_earliest
        start = min(observed_earliest, today)

    top_tracks = [
        {"track_id": track_id, "count": stat["count"], "seconds": stat["seconds"]}
        for track_id, stat in sorted(
            track_stats.items(),
            key=lambda item: (-item[1]["seconds"], -item[1]["count"], item[0]),
        )[:10]
    ]
    top_artists, unmatched_artists = _resolve_track_artists(con, track_stats)

    period = (end - start).days
    series = []
    for offset in range(period):
        day_key = (start + timedelta(days=offset)).isoformat()
        series.append(daily.get(day_key, {"date": day_key, "count": 0, "seconds": 0}))

    return {
        "days": "all" if month is None and days == "all" else period,
        "month": month,
        "timezone": tz,
        "today": today.isoformat(),
        "first_event_date": first_event_date.isoformat() if first_event_date else None,
        "totals": {key: sum(day[key] for day in series) for key in ("count", "seconds")},
        "daily": series,
        "hourly": hourly,
        "hourly_method": HOURLY_METHOD,
        "top_tracks": top_tracks,
        "top_artists": top_artists,
        "unmatched_artists": unmatched_artists,
    }
