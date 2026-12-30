from backend.likes import merge_order, save_likes_order
from backend.storage import Archive


def like(ident, day):
    return {"id": ident, "liked_at": f"2026-11-{day:02}T00:00:00.000000+00:00"}


def add_tracks(con, ids):
    con.executemany(
        """INSERT INTO tracks (id,title,artist,permalink_url,added_at)
        VALUES (?, 'Test', 'Artist', 'https://soundcloud.com/a/test', '2026-11-20')""",
        [(ident,) for ident in ids],
    )


def test_like_order_keeps_anchor_when_known_dates_conflict():
    current = ["a", "b", "c"]
    previous = ["a", "conflict", "b", "tie", "c"]
    dates = {"a": "08", "conflict": "09", "b": "10", "tie": "08", "c": "08"}
    assert merge_order(current, previous, dates) == previous


def test_likes_dates_and_order_survive_a_track_disappearing_and_a_neighbor_being_reliked(tmp_path):
    archive = Archive(tmp_path)
    with archive.connect() as con:
        add_tracks(con, ("1", "2", "3", "4"))
        assert save_likes_order(con, [like("1", 10), like("2", 8), like("3", 6)]) == [
            "1",
            "2",
            "3",
            "4",
        ]
        latest = [like("3", 11), like("1", 10)]
        assert save_likes_order(con, latest) == ["3", "1", "2", "4"]
        saved = con.execute("SELECT liked_at, likes_position, added_at FROM tracks WHERE id='2'")
        assert tuple(saved.fetchone()) == (like("2", 8)["liked_at"], 2, "2026-11-20")
        assert save_likes_order(con, latest) == ["3", "1", "2", "4"]


def test_previous_sync_order_restores_estimated_position_for_legacy_track(tmp_path):
    archive = Archive(tmp_path)
    with archive.connect() as con:
        add_tracks(con, ("1", "2", "3", "4"))
        con.execute("INSERT INTO runs (id,started_at,status) VALUES (1,'2026-11-01','completed')")
        con.executemany(
            "INSERT INTO run_tracks (run_id,track_id,title,artist,status) VALUES (1,?,?,?,?)",
            [(ident, "Test", "Artist", "downloaded") for ident in ("1", "2", "3")],
        )
        assert save_likes_order(con, [like("4", 12), like("1", 11), like("3", 8)]) == [
            "4",
            "1",
            "2",
            "3",
        ]
        saved = con.execute("SELECT liked_at, likes_position FROM tracks WHERE id='2'").fetchone()
        assert tuple(saved) == (None, 2)


def test_provider_uses_dates_from_the_current_page(monkeypatch):
    from backend.provider import SoundcloudLikes, SoundcloudUserIE

    pages = iter(
        [
            {
                "collection": [
                    {
                        "created_at": "2026-11-02T01:00:00+01:00",
                        "track": {"id": 1, "published_at": "2026-11-01T00:00:00Z"},
                    },
                    {"playlist": {"id": 2}},
                ]
            },
            {"collection": []},
        ]
    )
    monkeypatch.setattr(SoundcloudUserIE, "_call_api", lambda *args: next(pages))
    monkeypatch.setattr(SoundcloudUserIE, "_entries", lambda *args: iter([{"id": "1"}]))
    extractor = SoundcloudLikes(None)
    extractor._call_api("page1")
    (first,) = extractor._entries("url", "likes")
    assert first["liked_at"] == "2026-11-02T00:00:00.000000+00:00"
    assert first["released_at"] == 1793491200
    extractor._call_api("page2")
    (second,) = extractor._entries("url", "likes")
    assert second["liked_at"] is None and second["released_at"] is None


def test_sync_skips_unchanged_archive_and_release_updates(tmp_path):
    from backend.sync import ARCHIVE_TRACK, archive_values

    archive = Archive(tmp_path)
    track = {
        **like("1", 10),
        "title": "Title",
        "artist": "Artist",
        "permalink_url": "https://soundcloud.com/a/test",
        "released_at": 123,
    }
    with archive.connect() as con:
        con.execute(ARCHIVE_TRACK, archive_values("1", track, "unknown"))
        save_likes_order(con, [track])
    with archive.connect() as observer:
        version = observer.execute("PRAGMA data_version").fetchone()[0]
        with archive.connect() as con:
            con.execute(ARCHIVE_TRACK, archive_values("1", track, "unknown"))
            save_likes_order(con, [track])
            assert con.total_changes == 0
        assert observer.execute("PRAGMA data_version").fetchone()[0] == version

    with archive.connect() as con:

        def update(item, status="unknown"):
            return con.execute(ARCHIVE_TRACK, archive_values("1", item, status)).rowcount

        assert update({**track, "duration": 12}) == 1
        assert update({**track, "artwork_source": "cover"}) == 1
        assert update({**track, "artist": "Неизвестный исполнитель"}) == 0
        assert update(track, "available") == 1
        assert update(track, "available") == 0
        con.execute("UPDATE tracks SET local_only=1")
        assert update(track, "available") == 1
        row = con.execute(
            "SELECT artist, duration, artwork_source, availability, local_only, released_at FROM tracks"
        ).fetchone()
        assert tuple(row) == ("Artist", 12, "cover", "available", 0, 123)


def test_sync_statistics_and_history_share_invalidation_and_exclude_orphans(tmp_path):
    from unittest.mock import patch

    from fastapi import FastAPI
    from fastapi.testclient import TestClient

    from backend.read_cache import ReadCache
    from backend.routes.sync import sync_routes

    archive = Archive(tmp_path)
    reads = ReadCache(archive.db_path)
    app = FastAPI(lifespan=reads.lifespan)
    connect = archive.connect
    with connect() as con:
        con.execute("INSERT INTO runs (started_at,status) VALUES ('now','running')")
        con.executemany(
            """INSERT INTO run_tracks (run_id,track_id,title,artist,status)
               VALUES (?, ?, 'Title', 'Artist', 'downloaded')""",
            [(1, "1"), (99, "orphan")],
        )
    history = "/api/sync/history?include_tracks=false"
    statistics = "/api/sync/statistics"
    with patch.object(archive, "connect", wraps=connect) as opened:
        app.include_router(sync_routes(archive, None, reads))
        with TestClient(app) as client:
            summary = client.get(history).json()
            stats = client.get(statistics).json()
            assert summary["items"][0]["new_tracks"] == 1
            assert stats["outcomes"]["downloaded"] == {"events": 1, "unique_tracks": 1}
            with connect() as con:
                add_tracks(con, ["1"])
            assert client.get(history).json() == summary
            assert client.get(statistics).json() == stats
            assert opened.call_count == 2

            with connect() as con:
                con.execute("UPDATE run_tracks SET status='existing' WHERE run_id=1")
            assert client.get(history).json()["items"][0]["new_tracks"] == 0
            stats = client.get(statistics).json()
            assert stats["outcomes"]["downloaded"]["events"] == 0
            assert stats["recent_runs"][0]["outcomes"]["existing"] == 1
            with connect() as con:
                con.execute("INSERT INTO runs (started_at,status) VALUES ('later','failed')")
            recent = client.get(statistics).json()["recent_runs"]
            items = client.get(history).json()["items"]
            full = client.get("/api/sync/history").json()["items"]
            assert [run["id"] for run in recent] == [2, 1]
            for run, brief, detail in zip(recent, items, full, strict=True):
                assert run["id"] == brief["id"] == detail["id"]
                assert (
                    sum(run["outcomes"].values()) == brief["track_count"] == len(detail["tracks"])
                )
                assert run["outcomes"]["downloaded"] == brief["new_tracks"] == detail["new_tracks"]


def test_pruning_preserves_history_for_unpositioned_tracks_and_every_other_outcome(tmp_path):
    from backend.likes import historical_order, prune_old_run_tracks

    with Archive(tmp_path).connect() as con:
        add_tracks(con, ["saved", "legacy-a", "legacy-b"])
        con.execute("UPDATE tracks SET likes_position=0 WHERE id='saved'")
        con.executemany(
            "INSERT INTO runs (started_at,status) VALUES ('now',?)",
            [(s,) for s in ["completed"] * 12 + ["running", "failed", "interrupted"]],
        )
        other = ["downloaded", "failed", "missing", "removed", "unliked", "unknown", "unavailable"]
        con.executemany(
            """INSERT INTO run_tracks (run_id,track_id,title,artist,status)
               VALUES (?,?,'Track','Artist',?)""",
            [(run, "saved", "existing") for run in range(1, 16)]
            + [(1, ident, "existing") for ident in ("legacy-b", "legacy-a", "deleted")]
            + [(2, status, status) for status in other],
        )
        add_tracks(con, other)
        con.execute("UPDATE tracks SET likes_position=1 WHERE id NOT IN ('legacy-a','legacy-b')")
        legacy = {"legacy-a", "legacy-b"}
        before = historical_order(con, legacy)
        assert before == ["legacy-b", "legacy-a"]
        assert prune_old_run_tracks(con) == 2
        assert historical_order(con, legacy) == before
        assert [
            r[0]
            for r in con.execute(
                "SELECT run_id FROM run_tracks WHERE track_id='saved' ORDER BY run_id"
            )
        ] == list(range(3, 16))
        assert {r[0] for r in con.execute("SELECT status FROM run_tracks WHERE run_id=2")} == set(
            other
        )
        assert (
            con.execute("SELECT count(*) FROM run_tracks WHERE track_id='deleted'").fetchone()[0]
            == 1
        )
        assert prune_old_run_tracks(con) == 0


def test_completed_sync_prunes_only_after_order_is_saved(tmp_path):
    from backend.sync import SyncService

    archive = Archive(tmp_path)
    with archive.connect() as con:
        add_tracks(con, ["1"])
        con.executemany(
            "INSERT INTO runs (started_at,status) VALUES ('now',?)",
            [("completed",)] * 10 + [("running",)],
        )
        con.execute("INSERT INTO run_tracks VALUES (1,'1','Track','Artist','existing',NULL)")
    SyncService(archive, None).finish(11, {"1"}, [like("1", 10)], [], None)
    with archive.connect() as con:
        assert con.execute("SELECT likes_position FROM tracks").fetchone()[0] == 0
        assert con.execute("SELECT count(*) FROM run_tracks").fetchone()[0] == 0
