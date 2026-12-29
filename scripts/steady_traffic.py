#!/usr/bin/env python3
"""Sends requests at a steady rate and reports every failure.

It proves claims such as "no failed requests during a release" and measures how long a
failover takes. It uses only the standard library, so it runs anywhere.
"""

import argparse
import json
import ssl
import statistics
import sys
import threading
import time
import urllib.error
import urllib.request
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("urls", nargs="+", help="addresses to request in turn")
    parser.add_argument("--rate", type=float, default=50, help="requests per second")
    parser.add_argument("--seconds", type=float, default=30, help="how long to run")
    parser.add_argument("--stop-file", type=Path, help="stop early when this file appears")
    parser.add_argument("--api-key-file", type=Path, help="file with the events-api key")
    parser.add_argument("--certificate", type=Path, help="trust this self-signed certificate")
    arguments = parser.parse_args()
    if not 0 < arguments.rate <= 500:
        parser.error("--rate must be above 0 and at most 500")
    if not all(url.startswith(("http://", "https://")) for url in arguments.urls):
        parser.error("every address must start with http:// or https://")
    if not 0 < arguments.seconds <= 3600:
        parser.error("--seconds must be above 0 and at most 3600")
    return arguments


def main() -> int:
    arguments = parse_arguments()
    headers = {}
    if arguments.api_key_file:
        headers["X-API-Key"] = arguments.api_key_file.read_text().strip()
    tls = ssl.create_default_context(cafile=arguments.certificate)
    lock = threading.Lock()
    results: list[tuple[float, str, str, float]] = []
    started_at = time.monotonic()

    def send_request(url: str) -> None:
        sent_at = time.monotonic()
        answered_by = "nobody"
        try:
            # parse_arguments has already refused anything that is not HTTP or HTTPS.
            request = urllib.request.Request(url, headers=headers)  # noqa: S310
            with urllib.request.urlopen(  # noqa: S310
                request, timeout=10, context=tls
            ) as response:
                response.read()
                status = str(response.status)
                answered_by = " ".join(
                    response.headers.get(name, "?")
                    for name in ("X-Served-By-Cluster", "X-Release-Slot", "X-App-Version")
                )
        except urllib.error.HTTPError as error:
            status = str(error.code)
        except (OSError, TimeoutError) as error:
            status = type(error).__name__
        with lock:
            duration_ms = (time.monotonic() - sent_at) * 1000
            results.append((sent_at - started_at, status, answered_by, duration_ms))

    # Requests start on schedule even when earlier ones are slow, as real customers would.
    with ThreadPoolExecutor(max_workers=200) as pool:
        number = 0
        while (elapsed := time.monotonic() - started_at) < arguments.seconds:
            if arguments.stop_file and arguments.stop_file.exists():
                break
            if number <= elapsed * arguments.rate:
                pool.submit(send_request, arguments.urls[number % len(arguments.urls)])
                number += 1
            else:
                time.sleep(0.002)

    results.sort()
    failures = [result for result in results if not result[1].startswith("2")]
    durations = [result[3] for result in results]
    percentiles = statistics.quantiles(durations, n=100) if len(durations) > 1 else [0.0] * 99
    report = {
        "requests": len(results),
        "requests_per_second": round(len(results) / (time.monotonic() - started_at), 1),
        "failures": len(failures),
        "statuses": dict(Counter(result[1] for result in results)),
        "answered_by": dict(Counter(result[2] for result in results)),
        "duration_ms": {
            "p50": round(percentiles[49], 1),
            "p95": round(percentiles[94], 1),
            "p99": round(percentiles[98], 1),
        },
    }
    if failures:
        report["first_failure_after_seconds"] = round(failures[0][0], 1)
        report["last_failure_after_seconds"] = round(failures[-1][0], 1)
    print(json.dumps(report, indent=2))
    return 1 if failures or not results else 0


if __name__ == "__main__":
    sys.exit(main())
