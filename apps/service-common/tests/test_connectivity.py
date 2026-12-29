"""Checks that startup tests name the step that failed and never stop the service."""

import logging
import socket
from collections.abc import Iterator

import pytest
from service_common.connectivity import Dependency, check_dependencies


@pytest.fixture
def open_port() -> Iterator[int]:
    with socket.create_server(("127.0.0.1", 0)) as server:
        yield server.getsockname()[1]


def failing_login() -> None:
    raise PermissionError("password refused")


def test_everything_works(open_port: int, caplog: pytest.LogCaptureFixture) -> None:
    caplog.set_level(logging.INFO)
    dependency = Dependency("database", "127.0.0.1", open_port, True, lambda: None)
    assert check_dependencies([dependency], 5) == {"database": True}
    assert "database, login and query" in caplog.text
    assert "Startup checks finished: database ok" in caplog.text


@pytest.mark.parametrize(
    ("host", "use_open_port", "final_check", "failed_step"),
    [
        ("does-not-exist.invalid", True, None, "name lookup"),
        ("127.0.0.1", False, None, "connection"),
        ("127.0.0.1", True, failing_login, "login and query"),
    ],
)
def test_the_failed_step_is_named(
    open_port: int, caplog, host: str, use_open_port: bool, final_check, failed_step: str
) -> None:
    port = open_port if use_open_port else 9
    result = check_dependencies([Dependency("database", host, port, True, final_check)], 0)
    assert result == {"database": False}
    [failure] = [record for record in caplog.records if "failed" in record.message]
    assert failure.levelno == logging.ERROR
    assert failure.fields["step"] == failed_step
    assert failure.fields["reason"]


def test_an_optional_dependency_is_only_a_warning(caplog: pytest.LogCaptureFixture) -> None:
    check_dependencies([Dependency("quotes-api", "127.0.0.1", 9, required=False)], 0)
    assert {record.levelno for record in caplog.records} == {logging.WARNING}


def test_a_step_that_recovers_quickly_is_not_reported_as_a_failure(
    open_port: int, caplog: pytest.LogCaptureFixture
) -> None:
    outcomes = iter([PermissionError("not yet"), None])

    def recovering_login() -> None:
        if error := next(outcomes):
            raise error

    dependency = Dependency("database", "127.0.0.1", open_port, True, recovering_login)
    assert check_dependencies([dependency], 5) == {"database": True}
    assert not [record for record in caplog.records if record.levelno >= logging.WARNING]
