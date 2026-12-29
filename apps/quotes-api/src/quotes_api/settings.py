"""Settings for quotes-api. See service_common.settings for the shared ones."""

from pydantic import Field
from service_common.settings import CommonSettings


class QuotesSettings(CommonSettings):
    """Settings used only by quotes-api."""

    service_name: str = "quotes-api"
    # The share of quote requests that fail on purpose, from 0 (none) to 1 (all). It gives
    # the error panels and the failure drill something real to show.
    fault_rate: float = Field(default=0.0, ge=0.0, le=1.0)
    # The CPU load endpoint exists only for autoscaling tests, so it is off by default.
    load_endpoint_enabled: bool = False
