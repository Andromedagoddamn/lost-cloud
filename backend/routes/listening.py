"""Persist playback events and aggregate listening history by time zone."""

import re
from datetime import datetime, timezone
from typing import Annotated, Literal

from fastapi import APIRouter, HTTPException, Response
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, StringConstraints, field_validator

from ..listening import MIN_LISTENING_DATE, listening_statistics, parse_month, parse_timezone

Identifier = Annotated[str, StringConstraints(strict=True, min_length=1, max_length=255)]


class ListeningEvent(BaseModel):
    model_config = ConfigDict(extra="forbid")

    event_id: Identifier
    track_id: Identifier
    started_at: AwareDatetime
    seconds: Annotated[int, Field(strict=True, ge=1, le=2_147_483_647)]

    @field_validator("event_id", "track_id")
    @classmethod
    def validate_identifier(cls, value):
        if not value.isprintable() or value != value.strip():
            raise ValueError("Expected a printable identifier without surrounding whitespace")
        return value

    @field_validator("started_at", mode="before")
    @classmethod
    def validate_timestamp_format(cls, value):
        if not isinstance(value, str) or not re.fullmatch(
            r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}"
            r"(?:\.[0-9]{1,6})?(?:Z|[+-][0-9]{2}:[0-9]{2})",
            value,
        ):
            raise ValueError("Expected an RFC 3339 timestamp with an explicit offset")
        return value

    @field_validator("started_at")
    @classmethod
    def normalize_timestamp(cls, value):
        try:
            utc = value.astimezone(timezone.utc)
        except OverflowError as exc:
            raise ValueError("Timestamp is outside the supported UTC range") from exc
        if utc.date() < MIN_LISTENING_DATE:
            raise ValueError(f"Timestamp cannot precede {MIN_LISTENING_DATE} UTC")
        if utc > datetime.now(timezone.utc):
            raise ValueError("Timestamp cannot be in the future")
        return utc


def listening_routes(archive, reads):
    router = APIRouter(prefix="/api/listening")

    @router.post("/events", status_code=201, responses={200: {}, 409: {}})
    def record_event(body: ListeningEvent, response: Response):
        payload = (body.track_id, body.started_at.isoformat(timespec="microseconds"), body.seconds)
        with archive.connect() as con:
            inserted = con.execute(
                """INSERT INTO listening_events (event_id, track_id, started_at, seconds)
                   VALUES (?, ?, ?, ?) ON CONFLICT(event_id) DO NOTHING""",
                (body.event_id, *payload),
            ).rowcount
            if not inserted:
                saved = con.execute(
                    "SELECT track_id, started_at, seconds FROM listening_events WHERE event_id=?",
                    (body.event_id,),
                ).fetchone()
                if tuple(saved) != payload:
                    raise HTTPException(409, "event_id already belongs to a different event.")
                response.status_code = 200
        return {"event_id": body.event_id, "created": bool(inserted)}

    @router.get("/statistics")
    def statistics(
        days: Literal["7", "30", "90", "all"] | None = None,
        month: str | None = None,
        tz: str = "UTC",
    ):
        if days is not None and month is not None:
            raise HTTPException(422, "Нельзя одновременно указывать days и month.")
        try:
            tzinfo = parse_timezone(tz)
        except ValueError as exc:
            raise HTTPException(422, "Некорректный часовой пояс.") from exc
        if month is not None:
            try:
                parse_month(month)
            except ValueError as exc:
                raise HTTPException(422, "Некорректный формат месяца.") from exc
            resolved_days = None
        else:
            resolved_days = days or "30"

        today = datetime.now(timezone.utc).astimezone(tzinfo).date()

        def build():
            with archive.connect() as con:
                return listening_statistics(con, resolved_days, today, month=month, tz=tz)

        return reads.json(("listening", resolved_days, month, tz, today), build, domain="listening")

    return router
