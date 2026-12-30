"""Persist SoundCloud's order and keep archived tracks near their former neighbors."""

from bisect import bisect_left, bisect_right
from collections import defaultdict
from itertools import accumulate, groupby

from .storage import now


def merge_order(current, previous, dates=None):
    positions = {ident: index for index, ident in enumerate(current)}
    gaps = defaultdict(list)
    anchor = len(current)
    dated = sorted(
        (dates[ident], i) for i, ident in enumerate(current) if dates and dates.get(ident)
    )
    timestamps = [date for date, _ in dated]
    indices = [i for _, i in dated]
    earliest_older = list(accumulate(indices, min, initial=len(current)))
    latest_newer = list(reversed(list(accumulate(reversed(indices), max, initial=-1))))
    for ident in reversed(previous):
        if ident in positions:
            anchor = positions[ident]
            continue
        slot = anchor
        if dated and (date := dates.get(ident)):
            after_newer = latest_newer[bisect_right(timestamps, date)] + 1
            before_older = earliest_older[bisect_left(timestamps, date)]
            if after_newer <= before_older:
                slot = min(max(anchor, after_newer), before_older)
        gaps[slot].append(ident)
    order = []
    for index, ident in enumerate(current):
        order.extend(reversed(gaps[index]))
        order.append(ident)
    order.extend(reversed(gaps[len(current)]))
    return order


def prune_old_run_tracks(con, keep_completed_runs=10):
    """Drop redundant outcomes only after the track has a durable Likes position."""
    if keep_completed_runs < 0:
        raise ValueError("keep_completed_runs must be non-negative")
    return con.execute(
        """DELETE FROM run_tracks
           WHERE status='existing'
             AND run_id IN (SELECT id FROM runs WHERE status='completed'
                            ORDER BY id DESC LIMIT -1 OFFSET ?)
             AND EXISTS (SELECT 1 FROM tracks
                         WHERE id=run_tracks.track_id AND likes_position IS NOT NULL)""",
        (keep_completed_runs,),
    ).rowcount


def historical_order(con, archived):
    # Entries were inserted while traversing the SoundCloud listing, before
    # missing tracks were probed. Reconstruct those snapshots in insertion order.
    history = con.execute(
        """SELECT runs.id, run_tracks.track_id FROM runs JOIN run_tracks
        ON run_tracks.run_id = runs.id WHERE runs.status = 'completed'
        AND run_tracks.status IN ('existing', 'downloaded', 'failed')
        ORDER BY runs.id, run_tracks.rowid"""
    )
    order = []
    for _, entries in groupby(history, key=lambda row: row[0]):
        current = [ident for _, ident in entries if ident in archived]
        order = merge_order(current, order)
    return order


def save_likes_order(con, likes):
    likes = list(likes)
    rows = {
        ident: (position, liked_at)
        for ident, position, liked_at in con.execute(
            """SELECT id, likes_position, liked_at FROM tracks
            WHERE local_only=0 AND permalink_url NOT LIKE '%/sets/%' ORDER BY likes_position, id"""
        )
    }
    current = {track["id"]: track.get("liked_at") for track in likes if track["id"] in rows}
    previous = [ident for ident, (position, _) in rows.items() if position is not None]
    if rows and not previous:
        previous = historical_order(con, rows)
    dates = {ident: date for ident, (_, date) in rows.items()}
    dates.update({ident: date for ident, date in current.items() if date})
    known = set(previous)
    previous.extend(
        sorted(
            (
                ident
                for ident, date in dates.items()
                if date and ident not in known and ident not in current
            ),
            key=dates.__getitem__,
            reverse=True,
        )
    )
    order = merge_order(list(current), previous, dates)
    ordered = set(order)
    order.extend(ident for ident in rows if ident not in ordered)
    changes = [
        (position, dates[ident], ident)
        for position, ident in enumerate(order)
        if rows[ident] != (position, dates[ident])
    ]
    if changes:
        con.executemany("UPDATE tracks SET likes_position=?, liked_at=? WHERE id=?", changes)
    releases = con.executemany(
        """UPDATE tracks SET released_at=? WHERE id=? AND released_at IS NOT ?""",
        (
            (date, track["id"], date)
            for track in likes
            if (date := track.get("released_at")) is not None
        ),
    )
    if changes or releases.rowcount:
        con.execute("INSERT OR REPLACE INTO settings VALUES ('likes_revision', ?)", (now(),))
    return order
