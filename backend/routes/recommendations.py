"""Personal selections from the local archive and its listening history."""

from datetime import datetime, timedelta, timezone

from fastapi import APIRouter

from .library import LIBRARY, TRACK_FIELDS, catalog_items

TITLES = ("На повторе", "Давно не слушали", "Ещё не слушали")
MAX_TRACKS = 20


def recommendation_routes(archive, reads=None):
    router = APIRouter()

    @router.get("/api/recommendations")
    def recommendations():
        # Match the 30 UTC calendar days used by listening statistics.
        cutoff = (datetime.now(timezone.utc).date() - timedelta(days=29)).isoformat()
        audio = archive.audio_files.snapshot()
        artwork = archive.artwork_files.snapshot()

        def build():
            return selections(archive, cutoff, audio, artwork)

        if reads is None or audio.symlinks or artwork.symlinks:
            return build()
        return reads.json(
            ("recommendations", cutoff),
            build,
            revision=(audio.revision, artwork.revision),
            domain="recommendations",
        )

    return router


def selections(archive, cutoff, audio, artwork):
    groups = [[] for _ in TITLES]
    with archive.connect() as con:
        rows = con.execute(
            f"""
            WITH history AS (
                SELECT track_id, sum(seconds) AS lifetime,
                       sum(seconds) FILTER (WHERE started_at >= ?) AS recent
                FROM listening_events GROUP BY track_id
            )
            SELECT {TRACK_FIELDS},
                   CASE WHEN recent IS NOT NULL THEN 0
                        WHEN lifetime IS NOT NULL THEN 1 ELSE 2 END AS selection
            FROM tracks LEFT JOIN history ON tracks.id = history.track_id
            WHERE {LIBRARY} AND audio_file IS NOT NULL
            ORDER BY selection, coalesce(recent, lifetime) DESC, added_at DESC, id DESC
            """,
            (cutoff,),
        )
        for row in rows:
            group = groups[row["selection"]]
            if len(group) < MAX_TRACKS and audio.contains(row["audio_file"]):
                track = dict(row)
                del track["selection"]
                group.append(track)
                # Selection is ordered, so no earlier group can gain another track.
                if group is groups[-1] and len(group) == MAX_TRACKS:
                    break
    return {
        "items": [
            {"title": title, "tracks": catalog_items(group, audio, artwork)}
            for title, group in zip(TITLES, groups)
            if group
        ]
    }
