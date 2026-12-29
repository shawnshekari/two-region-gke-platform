"""The web endpoints of quotes-api."""

import logging
import random
import time
from datetime import UTC, datetime
from decimal import Decimal
from typing import Annotated

from fastapi import FastAPI, HTTPException, Path, Query
from pydantic import BaseModel
from service_common.request_handling import install_request_handling
from service_common.telemetry import configure_tracing

from quotes_api.pricing import price_at
from quotes_api.settings import QuotesSettings
from quotes_api.symbols import KNOWN_SYMBOLS

logger = logging.getLogger(__name__)

MAXIMUM_LOAD_SECONDS = 30


class SyntheticFaultError(Exception):
    """A failure that was requested through FAULT_RATE."""


class Quote(BaseModel):
    """One synthetic price."""

    symbol: str
    price: Decimal
    currency: str = "USD"
    as_of: datetime
    # A reminder to every caller that this is not market data.
    synthetic: bool = True


def create_application(settings: QuotesSettings) -> FastAPI:
    """Build the service from its settings."""
    app = FastAPI(title="quotes-api", version=settings.app_version)
    install_request_handling(app, settings)
    configure_tracing(app, settings)

    @app.get("/health/live")
    def is_alive() -> dict[str, str]:
        return {"status": "alive"}

    @app.get("/health/ready")
    def is_ready() -> dict[str, str]:
        # This service depends on nothing else, so it is ready as soon as it is running.
        return {"status": "ready"}

    @app.get("/quote")
    def list_symbols() -> dict[str, dict[str, str]]:
        return {"symbols": KNOWN_SYMBOLS}

    @app.get("/quote/{symbol}")
    def get_quote(symbol: Annotated[str, Path(pattern="^[A-Za-z]{1,5}$")]) -> Quote:
        normalised_symbol = symbol.upper()
        if normalised_symbol not in KNOWN_SYMBOLS:
            # The dashboard counts these lines. The pattern above keeps the symbol harmless.
            logger.warning(
                "Refused an unknown symbol",
                extra={"fields": {"kind": "unknown_symbol", "symbol": normalised_symbol}},
            )
            raise HTTPException(404, "Unknown symbol. GET /quote lists the known ones.")
        if random.random() < settings.fault_rate:  # noqa: S311 - not used for security
            try:
                raise SyntheticFaultError("This failure was requested through FAULT_RATE")
            except SyntheticFaultError as error:
                logger.exception("Synthetic fault")
                raise HTTPException(503, "The quote is temporarily unavailable.") from error
        price, as_of = price_at(normalised_symbol, datetime.now(tz=UTC))
        return Quote(symbol=normalised_symbol, price=price, as_of=as_of)

    if settings.load_endpoint_enabled:
        logger.warning("The CPU load endpoint is on. Use it only for autoscaling tests.")

        @app.get("/load")
        def create_cpu_load(
            seconds: Annotated[float, Query(gt=0, le=MAXIMUM_LOAD_SECONDS)] = 1.0,
        ) -> dict[str, float]:
            finish_at = time.perf_counter() + seconds
            while time.perf_counter() < finish_at:
                sum(number * number for number in range(1000))
            return {"seconds": seconds}

    return app
