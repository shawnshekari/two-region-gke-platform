"""Calculates synthetic prices.

The price depends only on the symbol and the time. No pod remembers anything, so every pod
in every cluster gives the same answer for the same second.
"""

import hashlib
import math
from datetime import UTC, datetime
from decimal import Decimal

from service_common.checks import require

LOWEST_BASE_PRICE = 20.0
BASE_PRICE_RANGE = 500.0
HOURLY_MOVEMENT = 0.02
MINUTE_MOVEMENT = 0.005


def _fractions_from_symbol(symbol: str) -> tuple[float, float, float]:
    """Turn a symbol into three stable numbers between 0 and 1."""
    digest = hashlib.sha256(symbol.encode()).digest()
    first, second, third = (
        int.from_bytes(digest[start : start + 8], "big") / 2**64 for start in (0, 8, 16)
    )
    return first, second, third


def price_at(symbol: str, moment: datetime) -> tuple[Decimal, datetime]:
    """Return the price and the exact second that it applies to."""
    require(bool(symbol), "symbol must not be empty")
    # A time without a zone would be read as local time and give a different price.
    require(moment.tzinfo is not None, "moment must have a time zone")
    as_of = moment.astimezone(UTC).replace(microsecond=0)
    seconds = as_of.timestamp()
    base_fraction, hourly_phase, minute_phase = _fractions_from_symbol(symbol)
    base_price = LOWEST_BASE_PRICE + base_fraction * BASE_PRICE_RANGE
    movement = HOURLY_MOVEMENT * math.sin(2 * math.pi * (seconds / 3600 + hourly_phase))
    movement += MINUTE_MOVEMENT * math.sin(2 * math.pi * (seconds / 60 + minute_phase))
    return Decimal(f"{base_price * (1 + movement):.2f}"), as_of
