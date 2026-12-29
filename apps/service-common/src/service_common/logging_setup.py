"""Structured JSON logs, one object per line, in the format that Cloud Logging understands.

Cloud Logging reads the level from a field named "severity". Error Reporting groups errors
by the "stack_trace" field. The BigQuery queries rely on the names used here.
"""

import json
import logging
import sys
import traceback
from contextvars import ContextVar
from datetime import UTC, datetime
from types import TracebackType
from typing import Any

from opentelemetry import trace

from service_common.checks import require
from service_common.settings import CommonSettings

logger = logging.getLogger(__name__)

# Set for each request, so that every log line written during it carries the same ID.
request_id_context: ContextVar[str | None] = ContextVar("request_id", default=None)
# Holds the key during a test transaction, so that it can be passed on to other services. It is
# None for customers. The key itself is never logged.
test_key_context: ContextVar[str | None] = ContextVar("test_key", default=None)


def is_test_transaction() -> bool:
    """Whether the current request was sent by the regression test."""
    return test_key_context.get() is not None


class CloudLoggingFormatter(logging.Formatter):
    """Turns a log record into one line of JSON."""

    def __init__(self, common_fields: dict[str, str], google_cloud_project: str) -> None:
        super().__init__()
        self._common_fields = common_fields
        self._google_cloud_project = google_cloud_project

    def format(self, record: logging.LogRecord) -> str:
        entry: dict[str, Any] = {
            "severity": record.levelname,
            "time": datetime.fromtimestamp(record.created, tz=UTC).isoformat(),
            "message": record.getMessage(),
            "logger": record.name,
            **self._common_fields,
            **getattr(record, "fields", {}),
        }
        if request_id := request_id_context.get():
            entry["request_id"] = request_id
            # Lets every query and dashboard panel leave out test transactions.
            entry["test_transaction"] = is_test_transaction()
        span_context = trace.get_current_span().get_span_context()
        if span_context.is_valid:
            trace_id = trace.format_trace_id(span_context.trace_id)
            entry["trace_id"] = trace_id
            if self._google_cloud_project:
                # These two names link the log line to the trace in the Google Cloud console.
                entry["logging.googleapis.com/trace"] = (
                    f"projects/{self._google_cloud_project}/traces/{trace_id}"
                )
                entry["logging.googleapis.com/spanId"] = trace.format_span_id(span_context.span_id)
        if record.exc_info:
            entry["stack_trace"] = "".join(traceback.format_exception(*record.exc_info))
        return json.dumps(entry, default=str)


def _log_crash(
    error_type: type[BaseException], error: BaseException, trace_back: TracebackType | None
) -> None:
    """Log an error that nothing else handled, just before the process stops."""
    if issubclass(error_type, KeyboardInterrupt):
        sys.__excepthook__(error_type, error, trace_back)
        return
    logger.critical(
        "The process is stopping because of an unexpected error",
        exc_info=(error_type, error, trace_back),
    )


def _install(formatter: logging.Formatter, level: str) -> None:
    """Send every log line, and the reason for any crash, through one formatter."""
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(formatter)
    logging.basicConfig(level=level, handlers=[handler], force=True)
    # Python would print a crash as plain text, which Error Reporting cannot group.
    sys.excepthook = _log_crash
    # These libraries log every call at INFO, which would repeat our own request log.
    logging.getLogger("httpx").setLevel(logging.WARNING)
    logging.getLogger("httpcore").setLevel(logging.WARNING)


def configure_startup_logging(service_name: str) -> None:
    """Basic logging for the moment before the settings have been read."""
    require(bool(service_name), "service_name must not be empty")
    _install(CloudLoggingFormatter({"service": service_name}, ""), "INFO")


def build_formatter(settings: CommonSettings) -> CloudLoggingFormatter:
    """Create the formatter, with the fields that identify where each line came from."""
    common_fields = {
        "service": settings.service_name,
        "version": settings.app_version,
        "cluster": settings.cluster_name,
        "release_slot": settings.release_slot,
    }
    return CloudLoggingFormatter(common_fields, settings.google_cloud_project)


def configure_logging(settings: CommonSettings) -> None:
    """Full logging, once the settings are known."""
    _install(build_formatter(settings), settings.log_level)
