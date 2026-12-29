"""Calls quotes-api from events-api."""

import logging
from datetime import datetime
from decimal import Decimal, InvalidOperation

import httpx
from service_common.logging_setup import request_id_context, test_key_context

logger = logging.getLogger(__name__)


class QuotesClient:
    """Fetches a price, or explains in the log why there is none."""

    def __init__(self, base_url: str) -> None:
        # Short limits, because a slow quote must not hold up the caller's event.
        self._client = httpx.Client(base_url=base_url, timeout=httpx.Timeout(1.5, connect=0.5))

    def close(self) -> None:
        self._client.close()

    def fetch(self, symbol: str) -> tuple[Decimal, datetime] | None:
        """Return the price and its time, or None if quotes-api cannot answer."""
        headers = {"X-Request-Id": request_id_context.get(), "X-Test-Key": test_key_context.get()}
        try:
            response = self._client.get(
                f"/quote/{symbol}",
                headers={name: value for name, value in headers.items() if value},
            )
            if response.status_code == httpx.codes.NOT_FOUND:
                logger.warning(
                    "quotes-api does not know this symbol, so the event is stored without a quote",
                    extra={"fields": {"symbol": symbol}},
                )
                return None
            response.raise_for_status()
            quote = response.json()
            return Decimal(quote["price"]), datetime.fromisoformat(quote["as_of"])
        except (httpx.HTTPError, KeyError, TypeError, ValueError, InvalidOperation) as error:
            logger.warning(
                "No quote was available, so the event is stored without one",
                extra={"fields": {"symbol": symbol, "reason": f"{type(error).__name__}: {error}"}},
            )
            return None
