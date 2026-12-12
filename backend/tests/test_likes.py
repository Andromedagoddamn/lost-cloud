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
