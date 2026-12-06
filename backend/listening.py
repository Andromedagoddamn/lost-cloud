"""Aggregate playback events from one SQLite snapshot."""

from datetime import datetime, timedelta


def listening_statistics(con, days, today):
    end = today + timedelta(days=1)
    con.execute("BEGIN")  # Use one snapshot for both aggregates.
    if days == "all":
        earliest = con.execute("SELECT min(started_at) FROM listening_events").fetchone()[0]
        start = datetime.fromisoformat(earliest).date() if earliest else today
    else:
        start = today - timedelta(days=int(days) - 1)
    period = (today - start).days + 1
    bounds = (start.isoformat(), end.isoformat())
    daily = {
        row["date"]: dict(row)
        for row in con.execute(
            """SELECT substr(started_at, 1, 10) AS date,
                      count(*) AS count, sum(seconds) AS seconds
               FROM listening_events WHERE started_at >= ? AND started_at < ?
               GROUP BY date""",
            bounds,
        )
    }
    top_tracks = [
        dict(row)
        for row in con.execute(
            """SELECT track_id, count(*) AS count, sum(seconds) AS seconds
               FROM listening_events WHERE started_at >= ? AND started_at < ?
               GROUP BY track_id ORDER BY seconds DESC, count DESC, track_id ASC
               LIMIT 10""",
            bounds,
        )
    ]

    series = []
    for offset in range(period):
        date = (start + timedelta(days=offset)).isoformat()
        series.append(daily.get(date, {"date": date, "count": 0, "seconds": 0}))
    return {
        "days": "all" if days == "all" else period,
        "totals": {key: sum(day[key] for day in series) for key in ("count", "seconds")},
        "daily": series,
        "top_tracks": top_tracks,
    }
