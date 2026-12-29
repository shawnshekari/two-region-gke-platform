"""Reads and writes events in the shared Postgres database."""

from dataclasses import dataclass
from datetime import datetime
from decimal import Decimal
from typing import Any
from uuid import UUID

from psycopg.rows import class_row, tuple_row
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool
from service_common.checks import require

from events_api.settings import EventsSettings

MAXIMUM_EVENTS_PER_QUERY = 100

# The queries are fixed text. Values from callers are always passed separately, so they can
# never change what a query does.
FIND_EVENT = """
    SELECT event_id, event_type, symbol, payload, quote_price, quote_as_of,
           received_by_cluster, received_at, is_test
    FROM events WHERE event_id = %s
"""
ADD_EVENT = """
    INSERT INTO events (event_id, event_type, symbol, payload, quote_price, quote_as_of,
                        received_by_cluster, is_test)
    VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
    ON CONFLICT (event_id) DO NOTHING
    RETURNING event_id, event_type, symbol, payload, quote_price, quote_as_of,
              received_by_cluster, received_at, is_test
"""
LATEST_EVENTS = """
    SELECT event_id, event_type, symbol, payload, quote_price, quote_as_of,
           received_by_cluster, received_at, is_test
    FROM events
    WHERE is_test = %(is_test)s
      AND (%(event_type)s::text IS NULL OR event_type = %(event_type)s)
    ORDER BY received_at DESC, event_id
    LIMIT %(limit)s
"""
COUNT_BY_TYPE = """
    SELECT event_type, count(*) FROM events
    WHERE is_test = %s GROUP BY event_type ORDER BY event_type
"""


@dataclass(frozen=True)
class StoredEvent:
    """One row of the events table."""

    event_id: UUID
    event_type: str
    symbol: str | None
    payload: dict[str, Any]
    quote_price: Decimal | None
    quote_as_of: datetime | None
    received_by_cluster: str
    received_at: datetime
    is_test: bool


class EventStorage:
    """All database access for the service."""

    def __init__(self, settings: EventsSettings) -> None:
        self._pool = ConnectionPool(
            settings.connection_string(settings.database_user, settings.read_database_password()),
            min_size=1,
            max_size=settings.database_pool_maximum,
            # Give up quickly, so that a database outage becomes a clear error.
            timeout=5,
            # Test each connection before use. After a database failover the old ones are dead.
            check=ConnectionPool.check_connection,
            open=False,
        )

    def open(self) -> None:
        # This does not wait for the database. The readiness check reports whether it works.
        self._pool.open(wait=False)

    def close(self) -> None:
        self._pool.close()

    def check(self) -> None:
        """Raise an error if the events table cannot be read."""
        with self._pool.connection(timeout=2) as connection:
            connection.execute("SELECT 1 FROM events LIMIT 1")

    def find(self, event_id: UUID) -> StoredEvent | None:
        """Return one event, or None if nothing has this ID."""
        with (
            self._pool.connection() as connection,
            connection.cursor(row_factory=class_row(StoredEvent)) as cursor,
        ):
            return cursor.execute(FIND_EVENT, (event_id,)).fetchone()

    def add(
        self,
        event_id: UUID,
        event_type: str,
        symbol: str | None,
        payload: dict[str, Any],
        quote: tuple[Decimal, datetime] | None,
        cluster_name: str,
        is_test: bool,
    ) -> StoredEvent | None:
        """Store an event. Return None if its ID is already in use."""
        require(bool(event_type), "event_type must not be empty")
        require(symbol is None or bool(symbol), "symbol must be None or not empty")
        require(bool(cluster_name), "cluster_name must not be empty")
        quote_price, quote_as_of = quote or (None, None)
        with (
            self._pool.connection() as connection,
            connection.cursor(row_factory=class_row(StoredEvent)) as cursor,
        ):
            return cursor.execute(
                ADD_EVENT,
                (
                    event_id,
                    event_type,
                    symbol,
                    Jsonb(payload),
                    quote_price,
                    quote_as_of,
                    cluster_name,
                    is_test,
                ),
            ).fetchone()

    def latest(self, limit: int, event_type: str | None, is_test: bool) -> list[StoredEvent]:
        """Return the newest customer events, or the newest test events."""
        require(
            1 <= limit <= MAXIMUM_EVENTS_PER_QUERY,
            f"limit must be 1 to {MAXIMUM_EVENTS_PER_QUERY}, not {limit}",
        )
        with (
            self._pool.connection() as connection,
            connection.cursor(row_factory=class_row(StoredEvent)) as cursor,
        ):
            return cursor.execute(
                LATEST_EVENTS,
                {"event_type": event_type, "limit": limit, "is_test": is_test},
            ).fetchall()

    def count_by_type(self, is_test: bool) -> dict[str, int]:
        """Count the customer events, or the test events, of each type."""
        with (
            self._pool.connection() as connection,
            connection.cursor(row_factory=tuple_row) as cursor,
        ):
            rows = cursor.execute(COUNT_BY_TYPE, (is_test,)).fetchall()
            return dict(rows)
