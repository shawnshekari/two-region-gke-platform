"""Runs a service with the same web server settings everywhere."""

import uvicorn
from fastapi import FastAPI

from service_common.settings import CommonSettings

# Kubernetes waits longer than this before it forces a pod to stop (see the Helm chart), so
# requests that have already started are allowed to finish.
GRACEFUL_SHUTDOWN_SECONDS = 20


def run_server(app: FastAPI, settings: CommonSettings) -> None:
    """Serve requests until Kubernetes asks the process to stop."""
    uvicorn.run(
        app,
        host="0.0.0.0",  # noqa: S104 - pods must accept traffic from the cluster network
        port=settings.port,
        # Our own logging is already set up and writes one line per request.
        log_config=None,
        access_log=False,
        server_header=False,
        timeout_graceful_shutdown=GRACEFUL_SHUTDOWN_SECONDS,
    )
