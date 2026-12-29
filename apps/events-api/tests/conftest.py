"""Connects the tests to a real, temporary Postgres. scripts/test_apps.sh starts it."""

import hashlib
import os
from collections.abc import Iterator
from pathlib import Path

import psycopg
import pytest
from events_api.application import create_application
from events_api.migrate import migrate
from events_api.settings import EventsSettings, MigrationSettings
from fastapi.testclient import TestClient

API_KEY = "test-api-key-with-enough-length"
TEST_KEY = "test-transaction-key"
APPLICATION_PASSWORD = "test-application-password"


@pytest.fixture(scope="session")
def secret_files(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Path]:
    folder = tmp_path_factory.mktemp("secrets")
    contents = {
        "api_key": API_KEY,
        "application": APPLICATION_PASSWORD,
        "migration": os.environ["TEST_MIGRATION_PASSWORD"],
    }
    for name, content in contents.items():
        (folder / name).write_text(content + "\n")
    return {name: folder / name for name in contents}


@pytest.fixture(scope="session")
def common_values() -> dict[str, object]:
    return {
        "app_version": "test",
        "cluster_name": "cluster-one",
        "release_slot": "blue",
        "startup_check_retry_seconds": 0,
        "database_host": "127.0.0.1",
        "database_port": int(os.environ["TEST_DATABASE_PORT"]),
        "database_ssl_mode": "disable",
    }


@pytest.fixture(scope="session")
def migration_settings(common_values, secret_files) -> MigrationSettings:
    return MigrationSettings(
        **common_values,
        migration_password_file=secret_files["migration"],
        application_password_file=secret_files["application"],
    )


@pytest.fixture(scope="session")
def settings(common_values, secret_files, migration_settings) -> EventsSettings:
    migrate(migration_settings)
    return EventsSettings(
        **common_values,
        database_password_file=secret_files["application"],
        api_key_file=secret_files["api_key"],
        test_key_sha256=hashlib.sha256(TEST_KEY.encode()).hexdigest(),
        # Nothing listens here, so quotes are unavailable unless a test replaces the client.
        quotes_api_url="http://127.0.0.1:9",
    )


@pytest.fixture
def client(settings: EventsSettings) -> Iterator[TestClient]:
    with TestClient(create_application(settings), headers={"X-API-Key": API_KEY}) as client:
        yield client


@pytest.fixture
def test_key_header() -> dict[str, str]:
    """The header that only the CI/CD user can send."""
    return {"X-Test-Key": TEST_KEY}


@pytest.fixture
def application_connection(settings: EventsSettings) -> Iterator[psycopg.Connection]:
    connection_string = settings.connection_string("events_app", APPLICATION_PASSWORD)
    with psycopg.connect(connection_string, autocommit=True) as connection:
        yield connection
