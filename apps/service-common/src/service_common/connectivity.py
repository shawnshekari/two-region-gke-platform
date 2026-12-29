"""Tests connections to other services at startup and logs each step in plain words.

A failure is reported but does not stop the process. If it did, a short outage somewhere else
would make every pod restart again and again. The readiness check keeps a pod out of service
until the things that it cannot work without are available.
"""

import logging
import socket
import time
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import TimeoutError as FutureTimeoutError
from dataclasses import dataclass

from service_common.checks import require

logger = logging.getLogger(__name__)

STEP_TIMEOUT_SECONDS = 5
RETRY_PAUSE_SECONDS = 0.5


@dataclass(frozen=True)
class Dependency:
    """Another service that this one connects to."""

    name: str
    host: str
    port: int
    # Whether this service can do its job without it.
    required: bool
    # An optional last step, such as logging in. It raises an error if it fails.
    final_check: Callable[[], None] | None = None

    def __post_init__(self) -> None:
        require(bool(self.name), "a dependency needs a name")
        require(bool(self.host), f"the dependency {self.name} needs a host")
        require(1 <= self.port <= 65535, f"{self.name}: {self.port} is not a valid port")


def _attempt(executor: ThreadPoolExecutor, step: Callable[[], object]) -> str | None:
    """Run one step once. Return the reason if it failed."""
    try:
        executor.submit(step).result(timeout=STEP_TIMEOUT_SECONDS)
    except FutureTimeoutError:
        return f"no answer within {STEP_TIMEOUT_SECONDS} seconds"
    # Any kind of failure is a result of the test, and the caller logs it.
    except Exception as error:  # noqa: BLE001
        return f"{type(error).__name__}: {error}"
    return None


def _run_steps(dependency: Dependency, retry_window_seconds: float) -> bool:
    """Test one dependency step by step, and stop at the first step that fails."""
    address = f"{dependency.host}:{dependency.port}"
    steps: list[tuple[str, Callable[[], object]]] = [
        ("name lookup", lambda: socket.getaddrinfo(dependency.host, dependency.port)),
        (
            "connection",
            lambda: socket.create_connection(
                (dependency.host, dependency.port), timeout=STEP_TIMEOUT_SECONDS
            ).close(),
        ),
    ]
    if dependency.final_check:
        steps.append(("login and query", dependency.final_check))

    # Name lookups have no time limit of their own, so each step runs in a separate thread.
    executor = ThreadPoolExecutor(max_workers=8)
    give_up_at = time.perf_counter() + retry_window_seconds
    try:
        for step_name, step in steps:
            started_at = time.perf_counter()
            attempts = 1
            while (reason := _attempt(executor, step)) and time.perf_counter() < give_up_at:
                time.sleep(RETRY_PAUSE_SECONDS)
                attempts += 1
            fields = {
                "kind": "startup_check",
                "dependency": dependency.name,
                "address": address,
                "step": step_name,
                "result": "failed" if reason else "passed",
                "attempts": attempts,
                "duration_ms": round((time.perf_counter() - started_at) * 1000, 2),
            }
            if reason:
                level = logging.ERROR if dependency.required else logging.WARNING
                logger.log(
                    level,
                    "Startup check failed: %s, %s to %s: %s",
                    dependency.name,
                    step_name,
                    address,
                    reason,
                    extra={"fields": fields | {"reason": reason}},
                )
                return False
            logger.info(
                "Startup check passed: %s, %s to %s",
                dependency.name,
                step_name,
                address,
                extra={"fields": fields},
            )
        return True
    finally:
        # Do not wait for a step that is stuck.
        executor.shutdown(wait=False, cancel_futures=True)


def check_dependencies(
    dependencies: list[Dependency], retry_window_seconds: float
) -> dict[str, bool]:
    """Test every dependency at the same time and log one summary line."""
    require(bool(dependencies), "there must be at least one dependency to check")
    names = {dependency.name for dependency in dependencies}
    require(len(names) == len(dependencies), "every dependency needs a different name")
    require(retry_window_seconds >= 0, "retry_window_seconds must not be negative")
    with ThreadPoolExecutor(max_workers=len(dependencies)) as executor:
        outcomes = list(
            executor.map(
                lambda dependency: _run_steps(dependency, retry_window_seconds), dependencies
            )
        )
    results = {
        dependency.name: outcome for dependency, outcome in zip(dependencies, outcomes, strict=True)
    }
    summary = ", ".join(
        f"{name} {'ok' if passed else 'FAILED'}" for name, passed in results.items()
    )
    level = logging.INFO if all(results.values()) else logging.WARNING
    logger.log(level, "Startup checks finished: %s", summary)
    return results
