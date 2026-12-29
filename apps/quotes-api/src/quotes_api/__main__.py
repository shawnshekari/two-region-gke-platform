"""Starts quotes-api. Run it with: python -m quotes_api"""

from service_common.logging_setup import configure_logging, configure_startup_logging
from service_common.server import run_server
from service_common.settings import load_settings
from service_common.telemetry import start_profiler

from quotes_api.application import create_application
from quotes_api.settings import QuotesSettings


def main() -> None:
    configure_startup_logging("quotes-api")
    settings = load_settings(QuotesSettings)
    configure_logging(settings)
    start_profiler(settings)
    run_server(create_application(settings), settings)


if __name__ == "__main__":
    main()
