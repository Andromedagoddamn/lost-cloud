import sqlite3
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import datetime

import pytest
from fastapi.testclient import TestClient

from backend.app import create_app
from backend.routes import listening

EVENTS = "/api/listening/events"
STATISTICS = "/api/listening/statistics"
EVENT = {
    "event_id": "play-1",
    "track_id": "101",
    "started_at": "2026-11-24T08:00:00Z",
    "seconds": 15,
}


def empty_hourly(**overrides):
    hours = [{"hour": hour, "count": 0, "seconds": 0} for hour in range(24)]
    for hour, value in overrides.items():
        hours[int(hour)] = {"hour": int(hour), **value}
    return hours


@pytest.fixture
def client(tmp_path, monkeypatch):
    class FixedClock(datetime):
        @classmethod
        def now(cls, tz=None):
            return cls(2026, 11, 24, 12, tzinfo=tz)

    monkeypatch.setattr(listening, "datetime", FixedClock)
    return TestClient(create_app(tmp_path))


def test_event_retries_are_atomic_and_persist_across_restart(client, tmp_path):
    with ThreadPoolExecutor(max_workers=4) as pool:
        responses = list(pool.map(lambda _: client.post(EVENTS, json=EVENT), range(8)))
    assert sorted(response.status_code for response in responses) == [200] * 7 + [201]
    for response in responses:
        assert response.json() == {"event_id": "play-1", "created": response.status_code == 201}

    restarted = TestClient(create_app(tmp_path))
    retry = restarted.post(EVENTS, json={**EVENT, "started_at": "2026-11-24T10:00:00+02:00"})
    assert retry.status_code == 200
    for change in (
        {"seconds": 16},
        {"track_id": "102"},
        {"started_at": "2026-11-24T09:00:00Z"},
    ):
        assert restarted.post(EVENTS, json={**EVENT, **change}).status_code == 409
    assert restarted.get(STATISTICS).json()["totals"] == {"count": 1, "seconds": 15}


def test_statistics_filter_and_group_by_utc_start_date(client):
    plays = [
        ("before", "101", "2026-11-18T00:59:59+01:00", 100),
        ("first", "101", "2026-11-18T02:00:00+02:00", 10),
        ("second", "101", "2026-11-24T00:30:00+01:00", 5),
        ("third", "102", "2026-11-24T08:00:00Z", 15),
        ("fourth", "103", "2026-11-24T09:00:00Z", 15),
    ]
    for event_id, track_id, started_at, seconds in plays:
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": event_id,
                    "track_id": track_id,
                    "started_at": started_at,
                    "seconds": seconds,
                },
            ).status_code
            == 201
        )

    result = client.get(STATISTICS, params={"days": 7}).json()
    assert result == {
        "days": 7,
        "month": None,
        "timezone": "UTC",
        "today": "2026-11-24",
        "first_event_date": "2026-11-17",
        "totals": {"count": 4, "seconds": 45},
        "daily": [
            {"date": "2026-11-18", "count": 1, "seconds": 10},
            *[{"date": f"2026-11-{day}", "count": 0, "seconds": 0} for day in range(19, 23)],
            {"date": "2026-11-23", "count": 1, "seconds": 5},
            {"date": "2026-11-24", "count": 2, "seconds": 30},
        ],
        "hourly": empty_hourly(
            **{
                "0": {"count": 1, "seconds": 10},
                "8": {"count": 1, "seconds": 15},
                "9": {"count": 1, "seconds": 15},
                "23": {"count": 1, "seconds": 5},
            }
        ),
        "hourly_method": "start_hour",
        "top_tracks": [
            {"track_id": "101", "count": 2, "seconds": 15},
            {"track_id": "102", "count": 1, "seconds": 15},
            {"track_id": "103", "count": 1, "seconds": 15},
        ],
        "top_artists": [],
        "unmatched_artists": {"count": 4, "seconds": 45, "track_count": 3},
    }
    for path, days in [(STATISTICS, 30), (f"{STATISTICS}?days=90", 90)]:
        wider = client.get(path).json()
        assert wider["days"] == len(wider["daily"]) == days
        assert wider["totals"] == {"count": 5, "seconds": 145}
        assert wider["first_event_date"] == "2026-11-17"


def test_statistics_empty_and_top_track_limit(client):
    empty = client.get(STATISTICS).json()
    assert len(empty["daily"]) == 30
    assert empty["totals"] == {"count": 0, "seconds": 0}
    assert empty["top_tracks"] == []
    assert empty["top_artists"] == []
    assert empty["unmatched_artists"] == {"count": 0, "seconds": 0, "track_count": 0}
    assert empty["first_event_date"] is None
    assert empty["hourly"] == empty_hourly()
    assert empty["hourly_method"] == "start_hour"

    for index in range(11):
        track_id = str(100 + index)
        assert (
            client.post(
                EVENTS,
                json={
                    **EVENT,
                    "event_id": track_id,
                    "track_id": track_id,
                    "seconds": index + 1,
                },
            ).status_code
            == 201
        )
    result = client.get(STATISTICS).json()
    assert result["totals"] == {"count": 11, "seconds": 66}
    assert [track["track_id"] for track in result["top_tracks"]] == [
        str(index) for index in range(110, 100, -1)
    ]


def test_all_time_history_skips_corrupt_dates_and_starts_at_first_valid_play(client, tmp_path):
    with closing(sqlite3.connect(tmp_path / "lostcloud.sqlite3")) as con, con:
        con.executemany(
            "INSERT INTO listening_events VALUES (?, 'bad', ?, 10)",
            enumerate(
                [
                    "0001-01-01T00:00:00+00:00",
                    "1999-12-31T23:59:59+00:00",
                    "2001-02-31T00:00:00+00:00",
                    "2002-invalid",
                    "2026-11-23invalid",
                    "9999-12-31T00:00:00+00:00",
                ]
            ),
        )
    empty = client.get(STATISTICS, params={"days": "all"}).json()
    assert empty["daily"] == [{"date": "2026-11-24", "count": 0, "seconds": 0}]
    assert empty["top_tracks"] == []

    play = {**EVENT, "started_at": "2026-11-22T11:00:00Z"}
    assert client.post(EVENTS, json=play).status_code == 201
    result = client.get(STATISTICS, params={"days": "all"}).json()
    assert result["days"] == "all"
    assert len(result["daily"]) == 3
    assert result["daily"][0] == {"date": "2026-11-22", "count": 1, "seconds": 15}
    assert result["totals"] == {"count": 1, "seconds": 15}
    assert result["top_tracks"] == [{"track_id": "101", "count": 1, "seconds": 15}]


def test_earliest_allowed_timestamp_is_inclusive_in_utc(client):
    event = {**EVENT, "started_at": "1999-12-31T23:00:00-01:00"}
    assert client.post(EVENTS, json=event).status_code == 201
    first = client.get(STATISTICS, params={"days": "all"}).json()["daily"][0]
    assert first == {"date": "2000-01-01", "count": 1, "seconds": 15}


def test_top_artists_counts_all_events_not_only_top_ten_tracks(client, tmp_path):
    # Check 07: Artist A has 12 tracks x 60s = 720s; Artist B has 1 track x 500s = 500s.
    # Artist A must rank #1 even though top_tracks is truncated to 10 entries.
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        for i in range(12):
            con.execute(
                """INSERT INTO tracks (id, title, artist, permalink_url, added_at)
                   VALUES (?, ?, 'Artist A', ?, '2026-11-01T00:00:00Z')""",
                (f"a-{i}", f"Track A{i}", f"https://soundcloud.com/artist-a/track-{i}"),
            )
        con.execute(
            """INSERT INTO tracks (id, title, artist, permalink_url, added_at)
               VALUES ('b-1', 'Long Track B', 'Artist B', 'https://soundcloud.com/artist-b/long', '2026-11-01T00:00:00Z')"""
        )

    for i in range(12):
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": f"ev-a-{i}",
                    "track_id": f"a-{i}",
                    "started_at": f"2026-11-24T08:{i:02d}:00Z",
                    "seconds": 60,
                },
            ).status_code
            == 201
        )
    assert (
        client.post(
            EVENTS,
            json={
                "event_id": "ev-b-1",
                "track_id": "b-1",
                "started_at": "2026-11-24T09:00:00Z",
                "seconds": 500,
            },
        ).status_code
        == 201
    )

    stats = client.get(STATISTICS, params={"days": "all"}).json()
    assert len(stats["top_tracks"]) == 10
    assert stats["top_tracks"][0]["track_id"] == "b-1"
    assert stats["top_artists"] == [
        {
            "artist_id": "soundcloud:artist-a",
            "artist": "Artist A",
            "count": 12,
            "seconds": 720,
            "track_count": 12,
            "sample_track_id": "a-0",
        },
        {
            "artist_id": "soundcloud:artist-b",
            "artist": "Artist B",
            "count": 1,
            "seconds": 500,
            "track_count": 1,
            "sample_track_id": "b-1",
        },
    ]
    assert stats["unmatched_artists"] == {"count": 0, "seconds": 0, "track_count": 0}


def test_top_artists_deduplicates_tables_separates_homonyms_and_tracks_unmatched(client, tmp_path):
    with sqlite3.connect(tmp_path / "lostcloud.sqlite3") as con:
        # Track 1 exists in tracks, artist_tracks, AND 3 run_tracks rows -> must be counted once.
        con.execute(
            """INSERT INTO tracks (id, title, artist, permalink_url, added_at)
               VALUES ('1', 'One', 'Echo', 'https://soundcloud.com/echo-uk/one', '2026-11-01T00:00:00Z')"""
        )
        con.execute(
            """INSERT INTO artist_tracks (id, title, artist, permalink_url)
               VALUES ('1', 'One', 'Echo', 'https://soundcloud.com/echo-uk/one')"""
        )
        for run_id in (1, 2, 3):
            con.execute(
                """INSERT INTO run_tracks (run_id, track_id, title, artist, status)
                   VALUES (?, '1', 'One', 'Echo', 'existing')""",
                (run_id,),
            )
        # Track 2 has the SAME display name 'Echo', but a DIFFERENT SoundCloud artist slug.
        con.execute(
            """INSERT INTO tracks (id, title, artist, permalink_url, added_at)
               VALUES ('2', 'Two', 'Echo', 'https://soundcloud.com/echo-us/two', '2026-11-01T00:00:00Z')"""
        )
        # Track 3 is same slug as Track 1 with a renamed display name -> merges under soundcloud:echo-uk.
        con.execute(
            """INSERT INTO artist_tracks (id, title, artist, permalink_url)
               VALUES ('3', 'Three', 'ECHO UK', 'https://soundcloud.com/echo-uk/three')"""
        )
        # Track 4 was deleted from tracks and only exists in multiple run_tracks rows.
        for run_id, name in (
            (1, "Old Name"),
            (2, "Deleted Artist"),
            (3, "Неизвестный исполнитель"),
        ):
            con.execute(
                """INSERT INTO run_tracks (run_id, track_id, title, artist, status)
                   VALUES (?, '4', 'Four', ?, 'existing')""",
                (run_id, name),
            )
        # Track 5 has placeholder artist only -> must go to unmatched_artists.
        con.execute(
            """INSERT INTO tracks (id, title, artist, permalink_url, added_at)
               VALUES ('5', 'Five', 'Неизвестный исполнитель', 'https://api.soundcloud.com/tracks/5', '2026-11-01T00:00:00Z')"""
        )

    events = [
        ("e1", "1", 100),
        ("e2", "2", 90),
        ("e3", "3", 40),
        ("e4", "4", 70),
        ("e5", "5", 30),
        ("e6", "999", 25),  # completely unknown track_id -> unmatched
    ]
    for event_id, track_id, seconds in events:
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": event_id,
                    "track_id": track_id,
                    "started_at": "2026-11-24T10:00:00Z",
                    "seconds": seconds,
                },
            ).status_code
            == 201
        )

    stats = client.get(STATISTICS, params={"days": "7"}).json()
    assert stats["totals"] == {"count": 6, "seconds": 355}
    assert stats["top_artists"] == [
        {
            "artist_id": "soundcloud:echo-uk",
            "artist": "Echo",
            "count": 2,
            "seconds": 140,
            "track_count": 2,
            "sample_track_id": "1",
        },
        {
            "artist_id": "soundcloud:echo-us",
            "artist": "Echo",
            "count": 1,
            "seconds": 90,
            "track_count": 1,
            "sample_track_id": "2",
        },
        {
            "artist_id": "name:deleted artist",
            "artist": "Deleted Artist",
            "count": 1,
            "seconds": 70,
            "track_count": 1,
            "sample_track_id": "4",
        },
    ]
    assert stats["unmatched_artists"] == {"count": 2, "seconds": 55, "track_count": 2}
    assert (
        sum(item["seconds"] for item in stats["top_artists"])
        + stats["unmatched_artists"]["seconds"]
        == stats["totals"]["seconds"]
    )


def test_dst_transitions_and_calendar_month_boundaries(client):
    # Europe/Athens in 2026:
    # - Spring forward: 2026-03-29 01:00Z (+02:00 -> +03:00)
    # - Fall back:      2026-10-25 01:00Z (+03:00 -> +02:00)
    events = [
        # Spring DST day (before +03 switch, +02 applies -> 2026-03-29 00:30+02:00)
        ("mar-dst-start", "101", "2026-03-28T22:30:00Z", 40),
        # Last day of March (+03 applies -> 2026-03-31 23:30+03:00 -> March 31)
        ("mar-last", "101", "2026-03-31T20:30:00Z", 50),
        # Crosses into April in Athens (+03 applies -> 2026-04-01 00:30+03:00 -> April 1, NOT March!)
        ("apr-first-athens", "102", "2026-03-31T21:30:00Z", 60),
        # Fall DST day before fallback (+03 applies -> 2026-10-25 00:30+03:00)
        ("oct-dst-before", "101", "2026-10-24T21:30:00Z", 70),
        # Fall DST day after fallback (+02 applies -> 2026-10-25 23:30+02:00 -> still Oct 25, NOT Oct 26!)
        ("oct-dst-after", "101", "2026-10-25T21:30:00Z", 80),
        # Last day of October (+02 applies -> 2026-10-31 23:30+02:00 -> October, NOT November!)
        ("oct-last-athens", "103", "2026-10-31T21:30:00Z", 90),
        # Crosses into November (+02 applies -> 2026-11-01 00:30+02:00 -> November)
        ("nov-first-athens", "104", "2026-10-31T22:30:00Z", 100),
    ]
    for event_id, track_id, started_at, seconds in events:
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": event_id,
                    "track_id": track_id,
                    "started_at": started_at,
                    "seconds": seconds,
                },
            ).status_code
            == 201
        )

    march_athens = client.get(STATISTICS, params={"month": "2026-03", "tz": "Europe/Athens"}).json()
    assert march_athens["month"] == "2026-03"
    assert march_athens["days"] == len(march_athens["daily"]) == 31
    assert march_athens["timezone"] == "Europe/Athens"
    assert march_athens["totals"] == {"count": 2, "seconds": 90}
    march_days = {
        day["date"]: day["seconds"] for day in march_athens["daily"] if day["seconds"] > 0
    }
    assert march_days == {"2026-03-29": 40, "2026-03-31": 50}
    assert march_athens["hourly"][0] == {"hour": 0, "count": 1, "seconds": 40}
    assert march_athens["hourly"][23] == {"hour": 23, "count": 1, "seconds": 50}

    april_athens = client.get(STATISTICS, params={"month": "2026-04", "tz": "Europe/Athens"}).json()
    assert april_athens["days"] == len(april_athens["daily"]) == 30
    assert april_athens["totals"] == {"count": 1, "seconds": 60}
    assert [d for d in april_athens["daily"] if d["seconds"] > 0] == [
        {"date": "2026-04-01", "count": 1, "seconds": 60}
    ]

    # Same UTC events in UTC place 2026-03-31T21:30:00Z into March, not April.
    march_utc = client.get(STATISTICS, params={"month": "2026-03", "tz": "UTC"}).json()
    assert march_utc["totals"] == {"count": 3, "seconds": 150}

    oct_athens = client.get(STATISTICS, params={"month": "2026-10", "tz": "Europe/Athens"}).json()
    assert oct_athens["days"] == len(oct_athens["daily"]) == 31
    assert oct_athens["totals"] == {"count": 3, "seconds": 240}
    oct_days = {day["date"]: day["seconds"] for day in oct_athens["daily"] if day["seconds"] > 0}
    assert oct_days == {"2026-10-25": 150, "2026-10-31": 90}
    assert oct_athens["hourly"][0] == {"hour": 0, "count": 1, "seconds": 70}
    assert oct_athens["hourly"][23] == {"hour": 23, "count": 2, "seconds": 170}

    nov_athens = client.get(STATISTICS, params={"month": "2026-11", "tz": "Europe/Athens"}).json()
    assert nov_athens["days"] == len(nov_athens["daily"]) == 30
    assert nov_athens["totals"] == {"count": 1, "seconds": 100}
    assert [d for d in nov_athens["daily"] if d["seconds"] > 0] == [
        {"date": "2026-11-01", "count": 1, "seconds": 100}
    ]

    # Leap year February vs non-leap February length
    assert client.get(STATISTICS, params={"month": "2024-02"}).json()["days"] == 29
    assert client.get(STATISTICS, params={"month": "2026-02"}).json()["days"] == 28


def test_read_cache_separates_timezone_period_and_month_and_invalidates_on_write(
    tmp_path, monkeypatch
):
    class FixedClock(datetime):
        @classmethod
        def now(cls, tz=None):
            return cls(2026, 11, 24, 22, 30, tzinfo=tz)

    monkeypatch.setattr(listening, "datetime", FixedClock)
    with TestClient(create_app(tmp_path)) as client:
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": "late-utc",
                    "track_id": "101",
                    "started_at": "2026-11-24T22:15:00Z",
                    "seconds": 30,
                },
            ).status_code
            == 201
        )
        # At 22:30Z, UTC is 2026-11-24 while Europe/Athens (+02:00) is already 2026-11-25!
        utc_7 = client.get(STATISTICS, params={"days": "7", "tz": "UTC"}).json()
        athens_7 = client.get(STATISTICS, params={"days": "7", "tz": "Europe/Athens"}).json()
        utc_month = client.get(STATISTICS, params={"month": "2026-11", "tz": "UTC"}).json()
        athens_month = client.get(
            STATISTICS, params={"month": "2026-11", "tz": "Europe/Athens"}
        ).json()

        assert utc_7["today"] == "2026-11-24"
        assert athens_7["today"] == "2026-11-25"
        assert utc_7["daily"][-1] == {"date": "2026-11-24", "count": 1, "seconds": 30}
        assert athens_7["daily"][-1] == {"date": "2026-11-25", "count": 1, "seconds": 30}
        assert utc_month["month"] == "2026-11" and utc_month["timezone"] == "UTC"
        assert athens_month["month"] == "2026-11" and athens_month["timezone"] == "Europe/Athens"
        assert utc_month["hourly"][22]["seconds"] == 30
        assert athens_month["hourly"][0]["seconds"] == 30

        # Writing a new event must invalidate cached read entries immediately.
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": "late-utc-2",
                    "track_id": "101",
                    "started_at": "2026-11-24T22:20:00Z",
                    "seconds": 45,
                },
            ).status_code
            == 201
        )
        refreshed = client.get(STATISTICS, params={"days": "7", "tz": "Europe/Athens"}).json()
        assert refreshed["totals"] == {"count": 2, "seconds": 75}


def test_history_start_date_persists_across_padded_windows_and_empty_all(client):
    empty_all = client.get(STATISTICS, params={"days": "all"}).json()
    assert empty_all["days"] == "all"
    assert empty_all["first_event_date"] is None
    assert empty_all["daily"] == [{"date": "2026-11-24", "count": 0, "seconds": 0}]

    # 10 days of history: 2026-11-15 .. 2026-11-24
    for day in range(15, 25):
        assert (
            client.post(
                EVENTS,
                json={
                    "event_id": f"day-{day}",
                    "track_id": "101",
                    "started_at": f"2026-11-{day:02d}T10:00:00Z",
                    "seconds": 60,
                },
            ).status_code
            == 201
        )

    all_stats = client.get(STATISTICS, params={"days": "all"}).json()
    month_stats = client.get(STATISTICS, params={"days": "30"}).json()
    assert all_stats["first_event_date"] == "2026-11-15"
    assert len(all_stats["daily"]) == 10
    assert month_stats["first_event_date"] == "2026-11-15"
    assert len(month_stats["daily"]) == 30
    assert (
        sum(1 for d in month_stats["daily"] if d["date"] < "2026-11-15" and d["seconds"] == 0) == 20
    )


@pytest.mark.parametrize(
    "change",
    [
        {"event_id": ""},
        {"event_id": " spaced "},
        {"track_id": 101},
        {"track_id": "x" * 256},
        {"started_at": "2026-11-24T08:00:00"},
        {"started_at": "1700000000"},
        {"started_at": "2026-02-30T08:00:00Z"},
        {"started_at": "2026-11-24T13:00:00Z"},
        {"started_at": "0001-01-01T00:00:00Z"},
        {"started_at": "0001-01-01T00:00:00+01:00"},
        {"started_at": "2000-01-01T00:00:00+01:00"},
        {"seconds": False},
        {"seconds": "15"},
        {"seconds": 1.5},
        {"seconds": 0},
        {"seconds": -1},
        {"seconds": 2_147_483_648},
        {"unexpected": "field"},
    ],
)
def test_invalid_event_is_rejected_without_writing(client, change):
    assert client.post(EVENTS, json={**EVENT, **change}).status_code == 422
    assert client.get(STATISTICS).json()["totals"]["count"] == 0


@pytest.mark.parametrize("days", ["", "0", "14", "7.0", "-7"])
def test_invalid_statistics_window(client, days):
    assert client.get(STATISTICS, params={"days": days}).status_code == 422


@pytest.mark.parametrize(
    "params",
    [
        {"days": "7", "month": "2026-11"},
        {"month": ""},
        {"month": "2026-00"},
        {"month": "2026-13"},
        {"month": "2026-3"},
        {"month": "26-11"},
        {"month": "2026-11-01"},
        {"month": "0000-01"},
        {"tz": ""},
        {"tz": "Mars/Olympus"},
        {"tz": "../etc/passwd"},
        {"tz": "/etc/localtime"},
        {"tz": "Europe/Athens "},
        {"tz": "x" * 65},
    ],
)
def test_invalid_month_and_timezone_parameters(client, params):
    assert client.get(STATISTICS, params=params).status_code == 422


def test_artist_metadata_updates_invalidate_cached_statistics(tmp_path):
    with (
        TestClient(create_app(tmp_path)) as client,
        closing(sqlite3.connect(tmp_path / "lostcloud.sqlite3")) as con,
    ):
        assert (
            client.post(EVENTS, json={**EVENT, "started_at": "2020-01-01T10:00:00Z"}).status_code
            == 201
        )
        path = STATISTICS + "?days=all"
        assert client.get(path).json()["top_artists"] == []
        for table, sql in [
            ("run_tracks", "INSERT INTO run_tracks VALUES (1,'101','T',?,'downloaded',NULL)"),
            (
                "artist_tracks",
                "INSERT INTO artist_tracks (id,title,artist,permalink_url) VALUES ('101','T',?,'url')",
            ),
            (
                "tracks",
                "INSERT INTO tracks (id,title,artist,permalink_url,added_at) VALUES ('101','T',?,'url','now')",
            ),
        ]:
            with con:
                con.execute(sql, (table,))
            assert client.get(path).json()["top_artists"][0]["artist"] == table


@pytest.mark.parametrize("month", ["0001-01", "9999-12"])
def test_supported_calendar_extremes_cannot_overflow(client, month):
    stats = client.get(STATISTICS, params={"month": month}).json()
    assert len(stats["daily"]) == 31
    assert stats["first_event_date"] is None
