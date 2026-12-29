#!/usr/bin/env python3
"""Sends a realistic mix of requests, so that the dashboards and service targets have data.

The pace rises and falls like a small business day. Most requests are normal ones. A few are the
mistakes that real callers make, such as an unknown ticker, and those must be refused. Whoever shows
the results has to say that this traffic was generated.
"""

import argparse
import json
import math
import random
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

EXPECTED_QUOTES = Path(__file__).parent.parent / "tests" / "regression" / "expected_quotes.json"
# How often each kind of request is sent, and the only answer that is right for it.
KINDS = {
    "read a quote": (62, 200),
    "read events": (22, 200),
    "count events": (4, 200),
    "store an event": (10, 201),
    "unknown ticker": (1, 404),
    "missing API key": (1, 401),
}
# Cloud Armor must block this. It looks like an attack but is harmless, because no part of the
# system uses the text. The local test cluster has no such firewall.
ATTACK = ("harmless attack", 0.3, 403)
WAVE_SECONDS = 600


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", required=True)
    parser.add_argument("--api-key-file", type=Path, required=True)
    parser.add_argument("--certificate", type=Path, help="trust this self-signed certificate")
    parser.add_argument("--minutes", type=float, default=30)
    parser.add_argument("--lowest-rate", type=float, default=25, help="requests per second")
    parser.add_argument("--highest-rate", type=float, default=60, help="requests per second")
    parser.add_argument("--with-attacks", action="store_true", help="also test Cloud Armor")
    arguments = parser.parse_args()
    if not arguments.base_url.startswith(("http://", "https://")):
        parser.error("--base-url must start with http:// or https://")
    if not 0 < arguments.minutes <= 180:
        parser.error("--minutes must be above 0 and at most 180")
    # Cloud Armor stops an address that sends more than 100 requests per second for a minute.
    if not 0 < arguments.lowest_rate <= arguments.highest_rate <= 90:
        parser.error("the rates must be above 0 and at most 90, with the lowest one first")
    return arguments


def build_request(kind: str, base_url: str, api_key: str, symbols: list) -> urllib.request.Request:
    """Prepare one request of the given kind."""
    with_key = {"X-API-Key": api_key}
    symbol = random.choice(symbols)  # noqa: S311 # Nothing secret depends on this choice.
    if kind == "store an event":
        event = {
            "event_id": str(uuid.uuid4()),
            "event_type": random.choice(["trade", "alert", "login"]),  # noqa: S311
            "symbol": symbol,
            "payload": {"source": "demo traffic"},
        }
        return urllib.request.Request(  # noqa: S310
            f"{base_url}/events",
            data=json.dumps(event).encode(),
            headers=with_key | {"Content-Type": "application/json"},
        )
    paths = {
        "read a quote": f"/quote/{symbol}",
        "read events": "/events?limit=20",
        "count events": "/events/stats",
        "unknown ticker": "/quote/ZZZZ",
        "missing API key": "/events",
        "harmless attack": "/quote/SCHW?test=%27%20OR%201%3D1%20UNION%20SELECT%20password--",
    }
    needs_key = kind in ("read events", "count events")
    return urllib.request.Request(  # noqa: S310
        base_url + paths[kind], headers=with_key if needs_key else {}
    )


def main() -> int:
    arguments = parse_arguments()
    api_key = arguments.api_key_file.read_text().strip()
    symbols = sorted(json.loads(EXPECTED_QUOTES.read_text())["known_symbols"])
    tls = ssl.create_default_context(cafile=arguments.certificate)
    weights = {kind: weight for kind, (weight, _) in KINDS.items()}
    right_answers = {kind: str(status) for kind, (_, status) in KINDS.items()}
    if arguments.with_attacks:
        kind, weight, status = ATTACK
        weights[kind], right_answers[kind] = weight, str(status)

    lock = threading.Lock()
    answers: Counter = Counter()

    def send(kind: str) -> None:
        request = build_request(kind, arguments.base_url, api_key, symbols)
        try:
            # parse_arguments has already refused anything that is not HTTP or HTTPS.
            with urllib.request.urlopen(request, timeout=10, context=tls) as response:  # noqa: S310
                response.read()
                answer = str(response.status)
        except urllib.error.HTTPError as error:
            answer = str(error.code)
        except (OSError, TimeoutError) as error:
            answer = type(error).__name__
        with lock:
            answers[(kind, answer)] += 1

    started_at = time.monotonic()
    middle = (arguments.highest_rate + arguments.lowest_rate) / 2
    swing = (arguments.highest_rate - arguments.lowest_rate) / 2
    next_request_at = 0.0
    with ThreadPoolExecutor(max_workers=200) as pool:
        while (elapsed := time.monotonic() - started_at) < arguments.minutes * 60:
            if elapsed < next_request_at:
                time.sleep(0.002)
                continue
            kind = random.choices(list(weights), weights.values())[0]  # noqa: S311
            pool.submit(send, kind)
            rate = middle - swing * math.cos(2 * math.pi * elapsed / WAVE_SECONDS)
            next_request_at += 1 / rate

    wrong = {
        f"{kind}: {answer}": count
        for (kind, answer), count in sorted(answers.items())
        if answer != right_answers[kind]
    }
    report = {
        "requests": answers.total(),
        "right_answers": answers.total() - sum(wrong.values()),
        "wrong_answers": wrong,
        "server_errors": sum(n for (_, answer), n in answers.items() if answer.startswith("5")),
        "by_kind": {f"{kind}: {answer}": n for (kind, answer), n in sorted(answers.items())},
    }
    print(json.dumps(report, indent=2))
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
