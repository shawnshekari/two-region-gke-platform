"""The web endpoints of events-api."""

import json
import logging
import secrets
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from datetime import datetime
from decimal import Decimal
from typing import Annotated, Any
from uuid import UUID

import psycopg
from fastapi import APIRouter, Depends, FastAPI, HTTPException, Query, Request, Response
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import JSONResponse
from fastapi.security import APIKeyHeader
from opentelemetry.instrumentation.httpx import HTTPXClientInstrumentor
from opentelemetry.instrumentation.psycopg import PsycopgInstrumentor
from pydantic import BaseModel, ConfigDict, Field, field_validator
from service_common.connectivity import Dependency, check_dependencies
from service_common.logging_setup import is_test_transaction
from service_common.request_handling import install_request_handling
from service_common.telemetry import configure_tracing

from events_api.quotes_client import QuotesClient
from events_api.settings import EventsSettings
from events_api.storage import MAXIMUM_EVENTS_PER_QUERY, EventStorage

logger = logging.getLogger(__name__)

EVENT_TYPE_PATTERN = "^[a-z][a-z0-9_]{0,49}$"
MAXIMUM_PAYLOAD_BYTES = 16 * 1024


class NewEvent(BaseModel):
    """What a caller sends. Unknown fields are refused, so that typing mistakes are noticed."""

    model_config = ConfigDict(extra="forbid")

    event_id: UUID
    event_type: str = Field(pattern=EVENT_TYPE_PATTERN)
    symbol: str | None = Field(default=None, pattern="^[A-Z]{1,5}$")
    payload: dict[str, Any] = Field(default_factory=dict)

    @field_validator("payload")
    @classmethod
    def payload_must_be_storable(cls, payload: dict[str, Any]) -> dict[str, Any]:
        try:
            # Postgres cannot store NaN or infinity in JSON.
            encoded = json.dumps(payload, allow_nan=False)
        except ValueError as error:
            raise ValueError("must contain only ordinary numbers") from error
        if len(encoded.encode()) > MAXIMUM_PAYLOAD_BYTES:
            raise ValueError(f"must be at most {MAXIMUM_PAYLOAD_BYTES} bytes")
        if "\\u0000" in encoded:
            raise ValueError("must not contain null characters")
        return payload


class Event(BaseModel):
    """What the service returns."""

    model_config = ConfigDict(from_attributes=True)

    event_id: UUID
    event_type: str
    symbol: str | None
    payload: dict[str, Any]
    quote_price: Decimal | None
    quote_as_of: datetime | None
    received_by_cluster: str
    received_at: datetime
    # True for events sent by the regression test. Customers never receive these.
    is_test: bool


def _report_database_problem(_request: Request, error: Exception) -> JSONResponse:
    """The database is down or too slow. Tell the caller that trying again is safe."""
    logger.error("The database is unavailable", exc_info=error)
    return JSONResponse(
        {"detail": "The database is temporarily unavailable. It is safe to try again."},
        status_code=503,
        headers={"Retry-After": "5"},
    )


def create_application(settings: EventsSettings) -> FastAPI:
    """Build the service from its settings."""
    storage = EventStorage(settings)
    quotes_client = QuotesClient(str(settings.quotes_api_url))
    expected_api_key = settings.read_api_key().encode()

    dependencies = [
        Dependency(
            "database",
            settings.database_host,
            settings.database_port,
            required=True,
            final_check=storage.check,
        ),
        # Events are stored without a quote when this one is unavailable.
        Dependency(
            "quotes-api",
            # An address without a host is refused by Dependency when the service starts.
            settings.quotes_api_url.host or "",
            # Pydantic fills in the usual port of http and https.
            settings.quotes_api_url.port or 0,
            required=False,
        ),
    ]

    @asynccontextmanager
    async def manage_connections(_app: FastAPI) -> AsyncIterator[None]:
        await run_in_threadpool(storage.open)
        await run_in_threadpool(
            check_dependencies, dependencies, settings.startup_check_retry_seconds
        )
        yield
        await run_in_threadpool(storage.close)
        quotes_client.close()

    app = FastAPI(title="events-api", version=settings.app_version, lifespan=manage_connections)
    install_request_handling(app, settings)
    configure_tracing(app, settings)
    HTTPXClientInstrumentor().instrument()
    PsycopgInstrumentor().instrument()
    app.add_exception_handler(psycopg.OperationalError, _report_database_problem)

    def require_api_key(
        supplied_key: Annotated[
            str | None, Depends(APIKeyHeader(name="X-API-Key", auto_error=False))
        ],
    ) -> None:
        # compare_digest takes the same time for any wrong key, so timing reveals nothing.
        if supplied_key is None or not secrets.compare_digest(
            supplied_key.encode(), expected_api_key
        ):
            reason = "missing" if supplied_key is None else "wrong"
            logger.warning(
                "Refused a request without a valid API key",
                extra={"fields": {"api_key": reason}},
            )
            raise HTTPException(401, "A valid X-API-Key header is required.")

    @app.get("/health/live")
    def is_alive() -> dict[str, str]:
        return {"status": "alive"}

    @app.get("/health/ready")
    def is_ready(response: Response) -> dict[str, str]:
        try:
            storage.check()
        except psycopg.Error as error:
            logger.warning(
                "Not ready, because the database check failed",
                extra={"fields": {"reason": f"{type(error).__name__}: {error}"}},
            )
            response.status_code = 503
            return {"status": "database unavailable"}
        return {"status": "ready"}

    protected = APIRouter(dependencies=[Depends(require_api_key)])

    @protected.post("/events", status_code=201)
    def add_event(new_event: NewEvent, response: Response) -> Event:
        quote = quotes_client.fetch(new_event.symbol) if new_event.symbol else None
        stored = storage.add(
            new_event.event_id,
            new_event.event_type,
            new_event.symbol,
            new_event.payload,
            quote,
            settings.cluster_name,
            is_test_transaction(),
        )
        if stored is not None:
            return Event.model_validate(stored)

        # The ID already exists. A repeat of the same event is fine and changes nothing.
        existing = storage.find(new_event.event_id)
        if existing is None:
            raise RuntimeError("An event disappeared between two queries")
        if (existing.event_type, existing.symbol, existing.payload, existing.is_test) != (
            new_event.event_type,
            new_event.symbol,
            new_event.payload,
            is_test_transaction(),
        ):
            logger.warning("Refused a different event with an ID that is already in use")
            raise HTTPException(409, "This event_id already belongs to a different event.")
        response.status_code = 200
        return Event.model_validate(existing)

    @protected.get("/events")
    def list_events(
        limit: Annotated[int, Query(ge=1, le=MAXIMUM_EVENTS_PER_QUERY)] = 20,
        event_type: Annotated[str | None, Query(pattern=EVENT_TYPE_PATTERN)] = None,
    ) -> list[Event]:
        # Customers see customer events, and the regression test sees only its own.
        events = storage.latest(limit, event_type, is_test_transaction())
        return [Event.model_validate(event) for event in events]

    @protected.get("/events/stats")
    def count_events() -> dict[str, dict[str, int]]:
        return {"events_by_type": storage.count_by_type(is_test_transaction())}

    app.include_router(protected)
    return app
