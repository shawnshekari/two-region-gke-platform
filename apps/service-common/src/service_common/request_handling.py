"""What happens around every request: IDs, response headers, logs and unexpected errors."""

import hashlib
import logging
import re
import secrets
import time
import uuid
from collections.abc import Awaitable, Callable, MutableMapping
from typing import Any

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.types import ASGIApp

from service_common.logging_setup import request_id_context, test_key_context
from service_common.settings import CommonSettings

logger = logging.getLogger(__name__)

Message = MutableMapping[str, Any]
Receive = Callable[[], Awaitable[Message]]
Send = Callable[[Message], Awaitable[None]]

MAXIMUM_BODY_BYTES = 64 * 1024
HEALTH_PATH_PREFIX = "/health/"
# A caller's ID is reused only if it is short and harmless, because it ends up in the logs.
SAFE_REQUEST_ID = re.compile(r"[A-Za-z0-9-]{8,64}")


async def _read_limited_body(receive: Receive) -> list[Message] | None:
    """Read the whole request body, or return None as soon as it is larger than allowed."""
    messages: list[Message] = []
    received_bytes = 0
    while True:
        message = await receive()
        messages.append(message)
        received_bytes += len(message.get("body", b""))
        if received_bytes > MAXIMUM_BODY_BYTES:
            return None
        if message["type"] != "http.request" or not message.get("more_body", False):
            return messages


class RequestHandlingMiddleware:
    """Adds identifying headers, writes one log line per request, and catches every error."""

    def __init__(self, app: ASGIApp, settings: CommonSettings) -> None:
        self._app = app
        self._test_key_sha256 = settings.test_key_sha256
        # These headers show which cluster and version answered. The failover and release
        # tests depend on them.
        self._identity_headers = [
            (b"x-served-by-cluster", settings.cluster_name.encode()),
            (b"x-release-slot", settings.release_slot.encode()),
            (b"x-app-version", settings.app_version.encode()),
        ]

    def _is_valid_test_key(self, supplied_key: str) -> bool:
        """Compare fingerprints, because this service does not know the key itself."""
        fingerprint = hashlib.sha256(supplied_key.encode()).hexdigest()
        return bool(self._test_key_sha256) and secrets.compare_digest(
            fingerprint, self._test_key_sha256
        )

    async def __call__(self, scope: Message, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self._app(scope, receive, send)
            return

        headers = dict(scope["headers"])
        supplied_id = headers.get(b"x-request-id", b"").decode("latin-1")
        supplied_id_is_safe = SAFE_REQUEST_ID.fullmatch(supplied_id) is not None
        request_id = supplied_id if supplied_id_is_safe else str(uuid.uuid4())
        context_token = request_id_context.set(request_id)
        supplied_test_key = headers.get(b"x-test-key", b"").decode("latin-1") or None
        test_key_is_valid = supplied_test_key is not None and self._is_valid_test_key(
            supplied_test_key
        )
        test_key_token = test_key_context.set(supplied_test_key if test_key_is_valid else None)
        started_at = time.perf_counter()
        response_status: int | None = None
        body_messages: list[Message] = []

        async def replay_receive() -> Message:
            # Hand over the body that was already read, then listen for a disconnect.
            return body_messages.pop(0) if body_messages else await receive()

        async def identified_send(message: Message) -> None:
            nonlocal response_status
            if message["type"] == "http.response.start":
                response_status = message["status"]
                message["headers"] = [
                    *message.get("headers", []),
                    *self._identity_headers,
                    (b"x-request-id", request_id.encode()),
                ]
                if test_key_is_valid:
                    message["headers"].append((b"x-test-transaction", b"true"))
            await send(message)

        async def respond(status: int, detail: str) -> None:
            # Once a response has started, its status can no longer be changed.
            if response_status is None:
                response = JSONResponse({"detail": detail}, status_code=status)
                await response(scope, receive, identified_send)

        try:
            if supplied_id and not supplied_id_is_safe:
                # The ID itself is not logged, because it may contain anything.
                logger.warning(
                    "Replaced a request ID that was not 8 to 64 letters, digits and dashes",
                    extra={"fields": {"supplied_length": len(supplied_id)}},
                )
            if supplied_test_key is not None and not test_key_is_valid:
                # Treating this as a customer request would mix test data with real data.
                logger.warning(
                    "Refused a test transaction with a wrong key",
                    extra={"fields": {"kind": "refused_test_transaction"}},
                )
                await respond(403, "Test transactions are limited to the CI/CD user.")
                return
            # The size is checked here because FastAPI would report it as a generic error.
            if scope["method"] not in ("GET", "HEAD"):
                limited_body = await _read_limited_body(receive)
                if limited_body is None:
                    logger.warning(
                        "Rejected a request body that was too large",
                        extra={"fields": {"maximum_bytes": MAXIMUM_BODY_BYTES}},
                    )
                    await respond(413, "The request body is too large.")
                    return
                body_messages.extend(limited_body)
            await self._app(scope, replay_receive, identified_send)
        # The last line of defence. It logs everything and never shows details to the caller.
        except Exception:
            logger.exception("Unhandled error while processing a request")
            await respond(500, "Internal server error.")
        finally:
            duration_ms = round((time.perf_counter() - started_at) * 1000, 2)
            self._write_request_log(scope, response_status or 500, duration_ms)
            test_key_context.reset(test_key_token)
            request_id_context.reset(context_token)

    @staticmethod
    def _write_request_log(scope: Message, status: int, duration_ms: float) -> None:
        # Successful health checks arrive every few seconds and would drown everything else.
        if scope["path"].startswith(HEALTH_PATH_PREFIX) and status < 400:
            return
        if status >= 500:
            level = logging.ERROR
        elif status >= 400:
            level = logging.WARNING
        else:
            level = logging.INFO
        # The route is the pattern, such as /quote/{symbol}, so that requests can be grouped.
        route = getattr(scope.get("route"), "path", "unmatched")
        logger.log(
            level,
            "%s %s returned %d",
            scope["method"],
            route,
            status,
            extra={
                "fields": {
                    "kind": "request",
                    "method": scope["method"],
                    "route": route,
                    "status": status,
                    "duration_ms": duration_ms,
                }
            },
        )


async def _explain_rejected_input(_request: Request, error: RequestValidationError) -> JSONResponse:
    """Say which field was wrong and why, without repeating what the caller sent."""
    problems = [
        {"field": ".".join(str(part) for part in problem["loc"]), "reason": problem["msg"]}
        for problem in error.errors()
    ]
    logger.warning("Rejected invalid input", extra={"fields": {"problems": problems}})
    return JSONResponse(
        {"detail": "The request is not valid.", "problems": problems}, status_code=422
    )


def install_request_handling(app: FastAPI, settings: CommonSettings) -> None:
    """Apply the shared request behaviour to a service."""
    app.add_exception_handler(RequestValidationError, _explain_rejected_input)
    app.add_middleware(RequestHandlingMiddleware, settings=settings)
