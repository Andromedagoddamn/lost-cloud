from concurrent.futures import ThreadPoolExecutor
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
        "totals": {"count": 4, "seconds": 45},
        "daily": [
            {"date": "2026-11-18", "count": 1, "seconds": 10},
            *[{"date": f"2026-11-{day}", "count": 0, "seconds": 0} for day in range(19, 23)],
            {"date": "2026-11-23", "count": 1, "seconds": 5},
            {"date": "2026-11-24", "count": 2, "seconds": 30},
        ],
        "top_tracks": [
            {"track_id": "101", "count": 2, "seconds": 15},
            {"track_id": "102", "count": 1, "seconds": 15},
            {"track_id": "103", "count": 1, "seconds": 15},
        ],
    }
    for path, days in [(STATISTICS, 30), (f"{STATISTICS}?days=90", 90)]:
        wider = client.get(path).json()
        assert wider["days"] == len(wider["daily"]) == days
        assert wider["totals"] == {"count": 5, "seconds": 145}


def test_statistics_empty_and_top_track_limit(client):
    empty = client.get(STATISTICS).json()
    assert len(empty["daily"]) == 30
    assert empty["totals"] == {"count": 0, "seconds": 0}
    assert empty["top_tracks"] == []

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
        {"started_at": "0001-01-01T00:00:00+01:00"},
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
