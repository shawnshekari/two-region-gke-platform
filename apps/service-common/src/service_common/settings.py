"""Settings that both services share, and one way to load them.

Settings come from environment variables. A wrong or missing value stops the service at
startup with a clear message, so that a broken configuration never serves traffic.
"""

import logging
import sys
from pathlib import Path
from typing import Literal, Self, TypeVar

from pydantic import Field, ValidationError, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

from service_common.checks import require

logger = logging.getLogger(__name__)

# These values are sent in response headers, so they may contain only harmless characters.
HEADER_SAFE_PATTERN = "^[A-Za-z0-9._-]{1,100}$"


class CommonSettings(BaseSettings):
    """Settings used by every service."""

    model_config = SettingsConfigDict(frozen=True)

    service_name: str = Field(pattern=HEADER_SAFE_PATTERN)
    app_version: str = Field(pattern=HEADER_SAFE_PATTERN)
    cluster_name: str = Field(pattern=HEADER_SAFE_PATTERN)
    release_slot: Literal["blue", "green"]
    port: int = Field(default=8080, ge=1024, le=65535)
    log_level: Literal["DEBUG", "INFO", "WARNING", "ERROR"] = "INFO"
    # The network rules of a new pod take a moment to load, and until then it is blocked. The
    # startup checks therefore repeat failed steps for this long before they report them.
    startup_check_retry_seconds: float = Field(default=8.0, ge=0.0, le=20.0)
    # The SHA-256 fingerprint of the key that marks test transactions. Only the CI/CD user has
    # the key itself. When this is empty, every request that claims to be a test is refused.
    test_key_sha256: str = Field(default="", pattern="^([0-9a-f]{64})?$")
    # Empty when the service runs outside Google Cloud.
    google_cloud_project: str = ""
    trace_exporter: Literal["none", "google_cloud"] = "none"
    trace_sample_ratio: float = Field(default=1.0, ge=0.0, le=1.0)
    profiler_enabled: bool = False

    @model_validator(mode="after")
    def google_cloud_features_need_a_project(self) -> Self:
        uses_google_cloud = self.trace_exporter == "google_cloud" or self.profiler_enabled
        require(
            bool(self.google_cloud_project) or not uses_google_cloud,
            "GOOGLE_CLOUD_PROJECT is needed for the trace exporter and for the profiler",
        )
        return self


SettingsType = TypeVar("SettingsType", bound=CommonSettings)


def load_settings(settings_class: type[SettingsType]) -> SettingsType:
    """Read the settings, or log every problem and stop the process."""
    try:
        return settings_class()
    except ValidationError as error:
        for problem in error.errors(include_input=False, include_url=False):
            setting_name = ".".join(str(part) for part in problem["loc"]) or "settings"
            logger.critical("Invalid configuration: %s: %s", setting_name.upper(), problem["msg"])
        sys.exit(1)


def read_secret_file(path: Path, minimum_length: int) -> str:
    """Read a secret from a mounted file. The error messages never contain the secret."""
    require(minimum_length >= 1, f"minimum_length must be at least 1, not {minimum_length}")
    try:
        secret = path.read_text(encoding="utf-8").strip()
    except OSError as error:
        raise ValueError(f"cannot read the secret file {path}: {error.strerror}") from error
    if len(secret) < minimum_length:
        raise ValueError(f"the secret in {path} is shorter than {minimum_length} characters")
    return secret
