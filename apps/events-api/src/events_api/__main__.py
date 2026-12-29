"""Starts events-api. Run it with: python -m events_api"""

from service_common.logging_setup import configure_logging, configure_startup_logging
from service_common.server import run_server
from service_common.settings import load_settings
from service_common.telemetry import start_profiler

from events_api.application import create_application
from events_api.settings import EventsSettings


def main() -> None:
    configure_startup_logging("events-api")
    settings = load_settings(EventsSettings)
    configure_logging(settings)
    start_profiler(settings)
    run_server(create_application(settings), settings)


if __name__ == "__main__":
    main()
