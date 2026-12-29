#!/usr/bin/env python3
"""Proves that a running version still gives the answers that callers rely on.

Every request is a test transaction. It carries the key that only the CI/CD user has, so the
events that it stores stay hidden from customers, and dashboards can leave its requests out.
It uses only the standard library, so it runs anywhere.
"""

import argparse
import json
import ssl
import sys
import urllib.error
import urllib.request
import uuid
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from decimal import Decimal
from pathlib import Path
from typing import Any

EXPECTED_QUOTES = Path(__file__).with_name("expected_quotes.json")
TEST_EVENT_TYPE = "regression_test"


@dataclass
class Answer:
    """What the service returned."""

    status: int
    headers: dict[str, str]
    body: Any


class Client:
    """Sends requests, and checks on each answer that the right version gave it."""

    def __init__(self, arguments: argparse.Namespace) -> None:
        self._base_url = arguments.base_url.rstrip("/")
        self._expected_version = arguments.expect_version
        self._tls = ssl.create_default_context(cafile=arguments.certificate)
        self._headers = {"Content-Type": "application/json"}
        if arguments.preview:
            self._headers["X-Release-Preview"] = "true"
        if arguments.api_key_file:
            self._headers["X-API-Key"] = arguments.api_key_file.read_text().strip()
        self._test_key = arguments.test_key_file.read_text().strip()

    def send(
        self, path: str, body: dict[str, Any] | None = None, as_customer: bool = False
    ) -> Answer:
        headers = dict(self._headers)
        if not as_customer:
            headers["X-Test-Key"] = self._test_key
        # parse_arguments has already refused anything that is not HTTP or HTTPS.
        request = urllib.request.Request(  # noqa: S310
            self._base_url + path,
            data=None if body is None else json.dumps(body).encode(),
            headers=headers,
        )
        try:
            response = urllib.request.urlopen(  # noqa: S310
                request, timeout=10, context=self._tls
            )
        except urllib.error.HTTPError as error:
            response = error
        with response:
            content = response.read()
            answer = Answer(
                response.status,
                {name.lower(): value for name, value in response.headers.items()},
                json.loads(content) if content else None,
            )
        version = answer.headers.get("x-app-version")
        if self._expected_version and version != self._expected_version:
            raise AssertionError(f"{path}: answered by {version}, not {self._expected_version}")
        return answer


def expect(description: str, actual: object, expected: object) -> None:
    if actual != expected:
        raise AssertionError(f"{description}: expected {expected!r} and got {actual!r}")


def check_price(description: str, price: str, expected: dict[str, Any]) -> None:
    lowest, highest = (
        Decimal(str(expected["lowest_price"])),
        Decimal(str(expected["highest_price"])),
    )
    if not lowest <= Decimal(price) <= highest:
        raise AssertionError(f"{description}: {price} is not between {lowest} and {highest}")


def require_test_marking(client: Client, path: str) -> None:
    """Stop before anything is stored if this version would treat the test as a customer."""
    answer = client.send(path)
    expect(f"{path} status", answer.status, 200)
    expect(f"{path} test marking", answer.headers.get("x-test-transaction"), "true")
    customer = client.send(path, as_customer=True)
    expect(f"{path} marking for customers", customer.headers.get("x-test-transaction"), None)


def quotes_checks(client: Client, expected: dict[str, Any]) -> dict[str, Callable[[], None]]:
    known = expected["known_symbols"]

    def the_list_is_unchanged() -> None:
        companies = {symbol: entry["company"] for symbol, entry in known.items()}
        listed = client.send("/quote").body["symbols"]
        # Only the differences are shown, because the whole list is too long to compare by eye.
        differences = [
            f"{symbol} is {listed.get(symbol)!r} and not {companies.get(symbol)!r}"
            for symbol in sorted(companies.keys() | listed.keys())
            if listed.get(symbol) != companies.get(symbol)
        ]
        expect("differences from the saved list", differences, [])

    def quote_is_right(symbol: str) -> None:
        # Lower case must work too.
        for spelling in (symbol, symbol.lower()):
            answer = client.send(f"/quote/{spelling}")
            expect(f"{spelling} status", answer.status, 200)
            fields = {name: answer.body.get(name) for name in ("symbol", "currency", "synthetic")}
            expect(spelling, fields, {"symbol": symbol, "currency": "USD", "synthetic": True})
            check_price(spelling, answer.body["price"], known[symbol])

    def is_refused(symbol: str, status: int) -> None:
        expect(f"{symbol} status", client.send(f"/quote/{symbol}").status, status)

    checks: dict[str, Callable[[], None]] = {"list of symbols": the_list_is_unchanged}
    for symbol in known:
        checks[f"quote for {symbol}"] = lambda symbol=symbol: quote_is_right(symbol)
    for symbol in expected["unknown_symbols"]:
        checks[f"unknown symbol {symbol}"] = lambda symbol=symbol: is_refused(symbol, 404)
    for symbol in expected["malformed_symbols"]:
        checks[f"malformed symbol {symbol}"] = lambda symbol=symbol: is_refused(symbol, 422)
    return checks


def events_checks(client: Client, expected: dict[str, Any]) -> dict[str, Callable[[], None]]:
    recent = f"/events?limit=100&event_type={TEST_EVENT_TYPE}"

    def new_event(symbol: str) -> dict[str, Any]:
        return {
            "event_id": str(uuid.uuid4()),
            "event_type": TEST_EVENT_TYPE,
            "symbol": symbol,
            "payload": {"source": "regression test"},
        }

    def event_is_stored_once_and_hidden() -> None:
        event = new_event("SCHW")
        created = client.send("/events", event)
        expect("new event status", created.status, 201)
        expect("new event is_test", created.body["is_test"], True)
        # A price proves that events-api reached quotes-api and passed the test key on.
        if created.body["quote_price"] is None:
            raise AssertionError("The event was stored without a price from quotes-api")
        check_price("event price", created.body["quote_price"], expected["known_symbols"]["SCHW"])
        expect("repeated event status", client.send("/events", event).status, 200)

        stored = [item["event_id"] for item in client.send(recent).body]
        expect("copies that the test sees", stored.count(event["event_id"]), 1)
        expect("events that customers see", client.send(recent, as_customer=True).body, [])
        counts = client.send("/events/stats", as_customer=True).body["events_by_type"]
        expect("customer statistics", counts.get(TEST_EVENT_TYPE), None)

    def event_with_an_unknown_symbol_is_kept() -> None:
        answer = client.send("/events", new_event(expected["unknown_symbols"][0]))
        expect("status", answer.status, 201)
        expect("price", answer.body["quote_price"], None)

    return {
        "event is stored once and hidden from customers": event_is_stored_once_and_hidden,
        "event with an unknown symbol is kept": event_with_an_unknown_symbol_is_kept,
    }


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("application", choices=["quotes-api", "events-api"])
    parser.add_argument("--base-url", required=True)
    parser.add_argument("--test-key-file", type=Path, required=True, help="the CI/CD user's key")
    parser.add_argument("--api-key-file", type=Path, help="needed for events-api")
    parser.add_argument("--certificate", type=Path, help="trust this self-signed certificate")
    parser.add_argument("--preview", action="store_true", help="test the version not yet live")
    parser.add_argument("--expect-version", help="fail if another version answers")
    parser.add_argument("--expected-quotes", type=Path, default=EXPECTED_QUOTES)
    arguments = parser.parse_args()
    if not arguments.base_url.startswith(("http://", "https://")):
        parser.error("--base-url must start with http:// or https://")
    if arguments.application == "events-api" and not arguments.api_key_file:
        parser.error("events-api needs --api-key-file")
    return arguments


def main() -> int:
    arguments = parse_arguments()
    client = Client(arguments)
    expected = json.loads(arguments.expected_quotes.read_text())
    if arguments.application == "quotes-api":
        first_path, checks = "/quote/SCHW", quotes_checks(client, expected)
    else:
        first_path, checks = "/events?limit=1", events_checks(client, expected)

    def run(check: Callable[[], None]) -> str | None:
        try:
            check()
        # Any kind of failure is a failed check, and it is reported below.
        except Exception as error:  # noqa: BLE001
            return str(error) or type(error).__name__
        return None

    if problem := run(lambda: require_test_marking(client, first_path)):
        print(f"FAILED: test transactions do not work, so nothing else was tried: {problem}")
        return 1
    with ThreadPoolExecutor(max_workers=8) as pool:
        problems = dict(zip(checks, pool.map(run, checks.values()), strict=True))
    failures = {name: problem for name, problem in problems.items() if problem}
    for name, problem in failures.items():
        print(f"FAILED: {name}: {problem}")
    print(f"{len(checks) - len(failures)} of {len(checks)} regression checks passed.")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
