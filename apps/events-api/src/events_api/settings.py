"""Settings for events-api and for the job that prepares its database."""

from pathlib import Path
from typing import Literal

from psycopg.conninfo import make_conninfo
from pydantic import Field, HttpUrl, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict
from service_common.checks import require
from service_common.settings import CommonSettings, read_secret_file

MINIMUM_SECRET_LENGTH = 16
ACCOUNT_NAME_PATTERN = "^[a-z_]{1,63}$"


class DatabaseAddress(BaseSettings):
    """Where the database is. Used by both the service and the schema job."""

    model_config = SettingsConfigDict(frozen=True)

    database_host: str = Field(min_length=1)
    database_port: int = Field(default=5432, ge=1, le=65535)
    database_name: str = Field(default="events", min_length=1)
    # "require" encrypts the connection. Only the local test database uses "disable".
    database_ssl_mode: Literal["disable", "require", "verify-ca"] = "require"

    def connection_string(self, user: str, password: str) -> str:
        """Build the connection settings, with limits that notice a dead database quickly."""
        require(bool(user), "the database user must not be empty")
        require(bool(password), "the database password must not be empty")
        return make_conninfo(
            host=self.database_host,
            port=self.database_port,
            dbname=self.database_name,
            sslmode=self.database_ssl_mode,
            user=user,
            password=password,
            connect_timeout=3,
            keepalives_idle=10,
            keepalives_interval=5,
            keepalives_count=2,
            tcp_user_timeout=10_000,
        )


class EventsSettings(CommonSettings, DatabaseAddress):
    """Settings used by the events-api service."""

    service_name: str = "events-api"
    database_user: str = Field(default="events_app", pattern=ACCOUNT_NAME_PATTERN)
    database_password_file: Path
    # Every pod opens this many connections at most. Two release slots with four pods
    # in each of two clusters can reach 16 pods, so a small number matters.
    database_pool_maximum: int = Field(default=3, ge=1, le=20)
    api_key_file: Path
    quotes_api_url: HttpUrl

    @model_validator(mode="after")
    def secrets_must_be_readable(self) -> "EventsSettings":
        self.read_database_password()
        self.read_api_key()
        return self

    def read_database_password(self) -> str:
        return read_secret_file(self.database_password_file, MINIMUM_SECRET_LENGTH)

    def read_api_key(self) -> str:
        return read_secret_file(self.api_key_file, MINIMUM_SECRET_LENGTH)


class MigrationSettings(CommonSettings, DatabaseAddress):
    """Settings used by the schema job, which has its own, more powerful account."""

    service_name: str = "events-api-migrations"
    migration_user: str = Field(default="events_migrations", pattern=ACCOUNT_NAME_PATTERN)
    migration_password_file: Path
    application_user: str = Field(default="events_app", pattern=ACCOUNT_NAME_PATTERN)
    application_password_file: Path

    @model_validator(mode="after")
    def secrets_must_be_readable(self) -> "MigrationSettings":
        self.read_migration_password()
        self.read_application_password()
        return self

    def read_migration_password(self) -> str:
        return read_secret_file(self.migration_password_file, MINIMUM_SECRET_LENGTH)

    def read_application_password(self) -> str:
        return read_secret_file(self.application_password_file, MINIMUM_SECRET_LENGTH)
