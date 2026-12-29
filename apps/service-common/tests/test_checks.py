"""Functions refuse wrong parameters, and crashes are logged in the normal format."""

import json
import subprocess
import sys

import pytest
from pydantic import ValidationError
from service_common.checks import require
from service_common.connectivity import Dependency, check_dependencies
from service_common.settings import CommonSettings, read_secret_file


def test_require_explains_what_was_wrong() -> None:
    require(True, "not used")
    with pytest.raises(ValueError, match="limit must be positive"):
        require(False, "limit must be positive")
    with pytest.raises(ValueError, match="needs an explanation"):
        require(True, "")


@pytest.mark.parametrize(
    ("name", "host", "port"), [("", "host", 80), ("db", "", 80), ("db", "host", 0)]
)
def test_a_wrong_dependency_is_refused(name: str, host: str, port: int) -> None:
    with pytest.raises(ValueError, match=r"needs|valid port"):
        Dependency(name, host, port, required=True)


def test_dependency_lists_are_checked() -> None:
    dependency = Dependency("db", "127.0.0.1", 9, required=True)
    with pytest.raises(ValueError, match="at least one"):
        check_dependencies([], 0)
    with pytest.raises(ValueError, match="different name"):
        check_dependencies([dependency, dependency], 0)
    with pytest.raises(ValueError, match="negative"):
        check_dependencies([dependency], -1)


def test_a_secret_needs_a_minimum_length(tmp_path) -> None:
    with pytest.raises(ValueError, match="at least 1"):
        read_secret_file(tmp_path / "secret", 0)


@pytest.mark.parametrize(
    "wrong_setting",
    [
        {"cluster_name": "two\nlines"},
        {"profiler_enabled": True},
        {"trace_exporter": "google_cloud"},
    ],
)
def test_unusable_settings_are_refused(wrong_setting: dict[str, object]) -> None:
    settings = {
        "service_name": "test",
        "app_version": "1.0.0",
        "cluster_name": "test",
        "release_slot": "blue",
    }
    with pytest.raises(ValidationError):
        CommonSettings(**(settings | wrong_setting))


def test_a_crash_is_logged_as_json() -> None:
    program = (
        "from service_common.logging_setup import configure_startup_logging\n"
        "configure_startup_logging('test')\n"
        "raise RuntimeError('deliberate crash')\n"
    )
    result = subprocess.run([sys.executable, "-c", program], capture_output=True, text=True)  # noqa: S603
    entry = json.loads(result.stdout)
    assert result.returncode == 1
    assert entry["severity"] == "CRITICAL"
    assert "deliberate crash" in entry["stack_trace"]
