import asyncio
import gzip
import json
from functools import lru_cache

from fastapi import APIRouter, Request
from fastapi.responses import Response

from ..http_encoding import accepts_gzip

RUN_STATUSES = ("running", "completed", "failed", "interrupted")
TRACK_STATUSES = ("downloaded", "existing", "failed", "unliked", "unavailable", "unknown")


TRACK_FIELDS = "track_id AS id, title, artist, status, error"


def recent_history(con, include_tracks):
    prev_factory = con.row_factory
    con.row_factory = None
    try:
        con.execute("BEGIN")
        if not include_tracks:
            return [
                {
                    "id": rid,
                    "started_at": started_at,
                    "finished_at": finished_at,
                    "status": status,
                    "error": error,
                    "track_count": track_count,
                    "new_tracks": new_tracks,
                    "completed_at": finished_at,
                    "tracks": [],
                }
                for rid, started_at, finished_at, status, error, track_count, new_tracks in con.execute("""
                    SELECT runs.id, runs.started_at, runs.finished_at, runs.status, runs.error,
                        (SELECT COUNT(*) FROM run_tracks WHERE run_id=runs.id) AS track_count,
                        (SELECT COUNT(*) FROM run_tracks
                         WHERE run_id=runs.id AND status='downloaded') AS new_tracks
                    FROM runs ORDER BY id DESC LIMIT 100
                """)
            ]
        runs = {
            rid: {
                "id": rid,
                "started_at": started_at,
                "finished_at": finished_at,
                "status": status,
                "error": error,
                "completed_at": finished_at,
                "tracks": [],
                "new_tracks": 0,
            }
            for rid, started_at, finished_at, status, error in con.execute(
                "SELECT id, started_at, finished_at, status, error FROM runs ORDER BY id DESC LIMIT 100"
            )
        }
        if not runs:
            return []
        min_id = min(runs)
        rows = con.execute(
            "SELECT run_id, track_id, title, artist, status, error "
            "FROM run_tracks WHERE run_id >= ? ORDER BY run_id, rowid",
            (min_id,),
        )
        for rid, tid, title, artist, status, error in rows:
            run = runs.get(rid)
            if run is not None:
                run["tracks"].append(
                    {"id": tid, "title": title, "artist": artist, "status": status, "error": error}
                )
                if status == "downloaded":
                    run["new_tracks"] += 1
        return list(runs.values())
    finally:
        con.row_factory = prev_factory


def _build_sync_statistics(con):
    prev_factory = con.row_factory
    con.row_factory = None
    try:
        con.execute("BEGIN")
        run_counts = dict.fromkeys(RUN_STATUSES, 0)
        run_counts.update(con.execute("SELECT status, COUNT(*) FROM runs GROUP BY status"))
        outcomes = {status: {"events": 0, "unique_tracks": 0} for status in TRACK_STATUSES}
        orphan = con.execute(
            "SELECT 1 FROM run_tracks WHERE run_id NOT IN (SELECT id FROM runs) LIMIT 1"
        ).fetchone()
        if orphan is None:
            # Pure covering-index streaming scan on run_tracks(status, track_id) — no temp B-tree!
            outcome_rows = con.execute("""
                SELECT status, SUM(cnt), COUNT(*)
                FROM (SELECT status, COUNT(*) AS cnt FROM run_tracks GROUP BY status, track_id)
                GROUP BY status
            """)
        else:
            outcome_rows = con.execute("""
                SELECT rt.status, COUNT(*) AS events, COUNT(DISTINCT rt.track_id) AS unique_tracks
                FROM run_tracks rt JOIN runs r ON r.id = rt.run_id
                GROUP BY rt.status
            """)
        for status, events, unique_tracks in outcome_rows:
            outcomes[status] = {"events": events, "unique_tracks": unique_tracks}

        recent_runs = {}
        for rid, started_at, finished_at, rstatus in con.execute(
            "SELECT id, started_at, finished_at, status FROM runs ORDER BY id DESC LIMIT 100"
        ):
            recent_runs[rid] = {
                "id": rid,
                "started_at": started_at,
                "finished_at": finished_at,
                "status": rstatus,
                "outcomes": dict.fromkeys(TRACK_STATUSES, 0),
            }
        if recent_runs:
            min_id = min(recent_runs)
            for rid, outcome, cnt in con.execute(
                "SELECT run_id, status, COUNT(*) FROM run_tracks "
                "WHERE run_id >= ? GROUP BY run_id, status",
                (min_id,),
            ):
                entry = recent_runs.get(rid)
                if entry is not None:
                    entry["outcomes"][outcome] = cnt

        return {
            "total_runs": sum(run_counts.values()),
            "run_counts": run_counts,
            "outcomes": outcomes,
            "recent_runs": list(recent_runs.values()),
        }
    finally:
        con.row_factory = prev_factory


def sync_routes(archive, service, reads):
    router = APIRouter()
    db = archive.connect

    @router.post("/api/sync")
    def sync():
        return service.start()

    # All tabs observing a run on this event loop share one completion callback.
    @lru_cache(maxsize=1)
    def on_loop(future, loop):
        return asyncio.wrap_future(future, loop=loop)

    @router.get("/api/sync/{run_id}/completion")
    async def completion(run_id: int):
        job = service.completion
        if not job or job[0] != run_id:
            return {"observed": False}
        future = on_loop(job[1], asyncio.get_running_loop())
        await asyncio.wait((future,), timeout=25)
        return {"observed": True, "finished": future.done()}

    @router.get("/api/sync/history")
    def history(request: Request, include_tracks: bool = True):
        if not include_tracks:
            def build_summary():
                with db() as con:
                    return {"items": recent_history(con, False)}

            return reads.json(("history",), build_summary)

        def build_full():
            with db() as con:
                body = json.dumps(
                    {"items": recent_history(con, True)},
                    ensure_ascii=False,
                    separators=(",", ":"),
                ).encode("utf-8")
            return body, gzip.compress(body, compresslevel=1, mtime=0)

        body, compressed = reads.get(("history_full",), build_full)
        headers = {"Vary": "Accept-Encoding"}
        if accepts_gzip(request.headers.get("accept-encoding", "")):
            headers["Content-Encoding"] = "gzip"
            return Response(compressed, media_type="application/json", headers=headers)
        return Response(body, media_type="application/json", headers=headers)

    @router.get("/api/sync/history/{run_id}/tracks")
    def history_tracks(run_id: int):
        def build():
            with db() as con:
                con.row_factory = None
                rows = con.execute(
                    "SELECT track_id, title, artist, status, error "
                    "FROM run_tracks WHERE run_id=? ORDER BY rowid",
                    (run_id,),
                )
                return {
                    "items": [
                        {"id": tid, "title": title, "artist": artist, "status": status, "error": err}
                        for tid, title, artist, status, err in rows
                    ]
                }

        return reads.json(("history_tracks", run_id), build)

    @router.get("/api/sync/statistics")
    def statistics():
        def build():
            with db() as con:
                return _build_sync_statistics(con)

        return reads.json(("sync_statistics",), build)

    return router
