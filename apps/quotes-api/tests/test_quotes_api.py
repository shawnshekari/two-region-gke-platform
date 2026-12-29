"""Checks prices, input rules and the test-only features of quotes-api."""

from datetime import UTC, datetime, timedelta

import pytest
from fastapi.testclient import TestClient
from pydantic import ValidationError
from quotes_api.application import create_application
from quotes_api.pricing import price_at
from quotes_api.settings import QuotesSettings

MOMENT = datetime(2026, 12, 28, 15, 30, 10, tzinfo=UTC)


def make_client(**overrides: object) -> TestClient:
    values = {"app_version": "test", "cluster_name": "test", "release_slot": "blue"} | overrides
    return TestClient(create_application(QuotesSettings(**values)))


def test_same_symbol_and_second_always_give_the_same_price() -> None:
    assert price_at("SCHW", MOMENT) == price_at("SCHW", MOMENT + timedelta(milliseconds=900))


def test_price_is_a_known_value() -> None:
    # A fixed value proves that separate processes agree, not only calls within this one.
    assert str(price_at("SCHW", MOMENT)[0]) == "375.47"


def test_prices_move_over_time_and_differ_by_symbol() -> None:
    assert len({price_at("SCHW", MOMENT + timedelta(minutes=n))[0] for n in range(10)}) > 1
    assert price_at("SCHW", MOMENT)[0] != price_at("GOOG", MOMENT)[0]


def test_quote_endpoint() -> None:
    body = make_client().get("/quote/schw").json()
    assert body["symbol"] == "SCHW"
    assert body["synthetic"] is True
    assert float(body["price"]) > 0


@pytest.mark.parametrize("symbol", ["TOOLONG", "AB1", "A-B"])
def test_bad_symbols_are_rejected(symbol: str) -> None:
    assert make_client().get(f"/quote/{symbol}").status_code == 422


def test_every_listed_symbol_has_a_quote() -> None:
    client = make_client()
    symbols = client.get("/quote").json()["symbols"]
    assert {"AMD", "INTC", "SCHW"} <= symbols.keys()
    assert {client.get(f"/quote/{symbol}").status_code for symbol in symbols} == {200}


def test_an_unknown_symbol_is_refused_and_logged(caplog: pytest.LogCaptureFixture) -> None:
    # A fault rate of 1 proves that a caller's mistake is not counted as a failure of ours.
    assert make_client(fault_rate=1.0).get("/quote/none").status_code == 404
    [entry] = [
        record.fields
        for record in caplog.records
        if getattr(record, "fields", {}).get("kind") == "unknown_symbol"
    ]
    assert entry["symbol"] == "NONE"


def test_fault_rate_makes_requests_fail_but_not_health_checks() -> None:
    client = make_client(fault_rate=1.0)
    assert client.get("/quote/SCHW").status_code == 503
    assert client.get("/health/ready").status_code == 200


@pytest.mark.parametrize("fault_rate", [-0.1, 1.1, "often"])
def test_bad_fault_rate_is_refused(fault_rate: object) -> None:
    with pytest.raises(ValidationError):
        make_client(fault_rate=fault_rate)


def test_load_endpoint_is_off_unless_enabled() -> None:
    assert make_client().get("/load?seconds=0.01").status_code == 404
    enabled = make_client(load_endpoint_enabled=True)
    assert enabled.get("/load?seconds=0.01").status_code == 200
    assert enabled.get("/load?seconds=31").status_code == 422


def test_a_price_needs_a_symbol_and_a_time_zone() -> None:
    with pytest.raises(ValueError, match="symbol"):
        price_at("", datetime.now(tz=UTC))
    with pytest.raises(ValueError, match="time zone"):
        price_at("SCHW", datetime(2026, 1, 1))  # noqa: DTZ001 - the mistake under test
