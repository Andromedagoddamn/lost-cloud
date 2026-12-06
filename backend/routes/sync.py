from fastapi import APIRouter

RUN_STATUSES = ("running", "completed", "failed", "interrupted")
TRACK_STATUSES = ("downloaded", "existing", "failed", "unliked", "unavailable", "unknown")


TRACK_FIELDS = "track_id AS id, title, artist, status, error"


def recent_history(con, include_tracks):
    con.execute("BEGIN")
    runs = {
        row["id"]: {**dict(row), "completed_at": row["finished_at"], "tracks": [], "new_tracks": 0}
        for row in con.execute("SELECT * FROM runs ORDER BY id DESC LIMIT 100")
    }
    if not runs:
        return []
    placeholders = ",".join("?" for _ in runs)
    selection = f"FROM run_tracks WHERE run_id IN ({placeholders})"
    if include_tracks:
        rows = con.execute(
            f"SELECT run_id, {TRACK_FIELDS} {selection} ORDER BY run_id, rowid", tuple(runs)
        )
        for row in rows:
            track = dict(row)
            run = runs[track.pop("run_id")]
            run["tracks"].append(track)
            run["new_tracks"] += track["status"] == "downloaded"
    else:
        for run in runs.values():
            run["track_count"] = 0
        for run_id, total, downloaded in con.execute(
            f"SELECT run_id, COUNT(*), SUM(status = 'downloaded') {selection} GROUP BY run_id",
            tuple(runs),
        ):
            runs[run_id].update(track_count=total, new_tracks=downloaded)
    return list(runs.values())


def sync_routes(archive, service):
    router = APIRouter()
    db = archive.connect

    @router.post("/api/sync")
    def sync():
        return service.start()

    @router.get("/api/sync/history")
    def history(include_tracks: bool = True):
        with db() as con:
            return {"items": recent_history(con, include_tracks)}

    @router.get("/api/sync/history/{run_id}/tracks")
    def history_tracks(run_id: int):
        with db() as con:
            rows = con.execute(
                f"SELECT {TRACK_FIELDS} FROM run_tracks WHERE run_id=? ORDER BY rowid", (run_id,)
            )
            return {"items": [dict(row) for row in rows]}

    @router.get("/api/sync/statistics")
    def statistics():
        with db() as con:
            con.execute("BEGIN")
            run_counts = dict.fromkeys(RUN_STATUSES, 0)
            run_counts.update(con.execute("SELECT status, COUNT(*) FROM runs GROUP BY status"))
            outcomes = {status: {"events": 0, "unique_tracks": 0} for status in TRACK_STATUSES}
            for row in con.execute("""
                SELECT rt.status, COUNT(*) AS events, COUNT(DISTINCT rt.track_id) AS unique_tracks
                FROM run_tracks rt JOIN runs r ON r.id = rt.run_id
                GROUP BY rt.status
            """):
                outcomes[row["status"]] = {
                    "events": row["events"],
                    "unique_tracks": row["unique_tracks"],
                }

            recent_runs = {}
            for row in con.execute("""
                WITH recent AS (SELECT * FROM runs ORDER BY id DESC LIMIT 100)
                SELECT r.id, r.started_at, r.finished_at, r.status,
                       rt.status AS outcome, COUNT(rt.track_id) AS events
                FROM recent r LEFT JOIN run_tracks rt ON rt.run_id = r.id
                GROUP BY r.id, rt.status
                ORDER BY r.id DESC
            """):
                if row["id"] not in recent_runs:
                    recent_runs[row["id"]] = {
                        "id": row["id"],
                        "started_at": row["started_at"],
                        "finished_at": row["finished_at"],
                        "status": row["status"],
                        "outcomes": dict.fromkeys(TRACK_STATUSES, 0),
                    }
                if row["outcome"] is not None:
                    recent_runs[row["id"]]["outcomes"][row["outcome"]] = row["events"]

            return {
                "total_runs": sum(run_counts.values()),
                "run_counts": run_counts,
                "outcomes": outcomes,
                "recent_runs": list(recent_runs.values()),
            }

    return router
