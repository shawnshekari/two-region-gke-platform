"""Checks the behaviour that every service shares."""

import hashlib
import io
import json
import logging
from collections.abc import Callable, Iterator

import pytest
from fastapi import FastAPI, Request
from fastapi.testclient import TestClient
from service_common.logging_setup import build_formatter
from service_common.request_handling import MAXIMUM_BODY_BYTES, install_request_handling
from service_common.settings import CommonSettings, load_settings

TEST_KEY = "a-long-random-test-key"
SETTINGS = CommonSettings(
    test_key_sha256=hashlib.sha256(TEST_KEY.encode()).hexdigest(),
    service_name="test-service",
    app_version="1.2.3",
    cluster_name="test-cluster",
    release_slot="blue",
    google_cloud_project="test-project",
)


@pytest.fixture
def client() -> TestClient:
    app = FastAPI()
    install_request_handling(app, SETTINGS)

    @app.get("/items/{item_id}")
    def get_item(item_id: int) -> dict[str, int]:
        return {"item_id": item_id}

    @app.get("/broken")
    def fail() -> None:
        raise RuntimeError("secret internal detail")

    @app.post("/echo")
    async def echo(request: Request) -> dict[str, int]:
        return {"length": len(await request.body())}

    @app.get("/health/ready")
    def ready() -> dict[str, str]:
        return {"status": "ready"}

    return TestClient(app)


@pytest.fixture
def read_logs() -> Iterator[Callable[[], list[dict]]]:
    """Collect the log lines exactly as the service would print them."""
    output = io.StringIO()
    handler = logging.StreamHandler(output)
    handler.setFormatter(build_formatter(SETTINGS))
    root_logger = logging.getLogger()
    previous_level = root_logger.level
    root_logger.addHandler(handler)
    root_logger.setLevel("INFO")
    yield lambda: [json.loads(line) for line in output.getvalue().splitlines()]
    root_logger.removeHandler(handler)
    root_logger.setLevel(previous_level)


def test_every_response_says_who_answered(client: TestClient) -> None:
    headers = client.get("/items/1").headers
    assert headers["x-served-by-cluster"] == "test-cluster"
    assert headers["x-release-slot"] == "blue"
    assert headers["x-app-version"] == "1.2.3"


def test_a_safe_request_id_is_kept_and_an_unsafe_one_is_replaced(client: TestClient) -> None:
    kept = client.get("/items/1", headers={"X-Request-Id": "caller-id-123"})
    assert kept.headers["x-request-id"] == "caller-id-123"
    replaced = client.get("/items/1", headers={"X-Request-Id": 'bad" id {}'})
    assert replaced.headers["x-request-id"] != 'bad" id {}'


def test_request_log_has_the_fields_that_the_queries_use(client: TestClient, read_logs) -> None:
    client.get("/items/7", headers={"X-Request-Id": "caller-id-123"})
    [entry] = [entry for entry in read_logs() if entry.get("kind") == "request"]
    assert entry["severity"] == "INFO"
    assert entry["route"] == "/items/{item_id}"
    assert entry["status"] == 200
    assert entry["duration_ms"] >= 0
    assert entry["request_id"] == "caller-id-123"
    assert (entry["cluster"], entry["release_slot"], entry["version"]) == (
        "test-cluster",
        "blue",
        "1.2.3",
    )


def test_unexpected_error_is_logged_in_full_but_hidden_from_the_caller(
    client: TestClient, read_logs
) -> None:
    response = client.get("/broken")
    assert response.status_code == 500
    assert "secret internal detail" not in response.text
    assert response.headers["x-served-by-cluster"] == "test-cluster"
    entries = read_logs()
    assert any("secret internal detail" in entry.get("stack_trace", "") for entry in entries)
    [request_log] = [entry for entry in entries if entry.get("kind") == "request"]
    assert (request_log["severity"], request_log["status"]) == ("ERROR", 500)


def test_invalid_input_is_explained_without_repeating_it(client: TestClient, read_logs) -> None:
    response = client.get("/items/not-a-number")
    assert response.status_code == 422
    assert response.json()["problems"][0]["field"] == "path.item_id"
    assert "not-a-number" not in response.text
    assert any(entry["message"] == "Rejected invalid input" for entry in read_logs())


def test_body_size_limit(client: TestClient) -> None:
    assert client.post("/echo", content=b"x" * MAXIMUM_BODY_BYTES).json() == {
        "length": MAXIMUM_BODY_BYTES
    }
    assert client.post("/echo", content=b"x" * (MAXIMUM_BODY_BYTES + 1)).status_code == 413


def test_successful_health_checks_are_not_logged(client: TestClient, read_logs) -> None:
    assert client.get("/health/ready").status_code == 200
    assert [entry for entry in read_logs() if entry.get("kind") == "request"] == []


def test_bad_settings_stop_the_process_and_name_the_problem(
    monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    for name, value in {"SERVICE_NAME": "x", "APP_VERSION": "1", "CLUSTER_NAME": "c"}.items():
        monkeypatch.setenv(name, value)
    monkeypatch.setenv("RELEASE_SLOT", "purple")
    with pytest.raises(SystemExit) as stopped:
        load_settings(CommonSettings)
    assert stopped.value.code == 1
    assert "RELEASE_SLOT" in caplog.text


def test_a_valid_test_key_marks_the_request(client: TestClient, read_logs) -> None:
    response = client.get("/items/1", headers={"X-Test-Key": TEST_KEY})
    assert response.headers["x-test-transaction"] == "true"
    client.get("/items/1")
    marks = [entry["test_transaction"] for entry in read_logs() if entry.get("kind") == "request"]
    assert marks == [True, False]


def test_a_wrong_test_key_is_refused_and_never_logged(client: TestClient, read_logs) -> None:
    response = client.get("/items/1", headers={"X-Test-Key": "wrong-key-value"})
    assert response.status_code == 403
    assert "x-test-transaction" not in response.headers
    entries = read_logs()
    assert any(entry.get("kind") == "refused_test_transaction" for entry in entries)
    assert "wrong-key-value" not in json.dumps(entries)


def test_no_key_is_valid_when_test_transactions_are_off() -> None:
    app = FastAPI()
    install_request_handling(app, SETTINGS.model_copy(update={"test_key_sha256": ""}))
    assert TestClient(app).get("/", headers={"X-Test-Key": TEST_KEY}).status_code == 403


def test_rejections_say_why(client: TestClient, read_logs) -> None:
    client.post("/echo", content=b"x" * (64 * 1024 + 1))
    client.get("/items/1", headers={"X-Request-Id": "bad id!"})
    entries = read_logs()
    messages = [entry["message"] for entry in entries]
    assert "Rejected a request body that was too large" in messages
    assert any(message.startswith("Replaced a request ID") for message in messages)
    assert "bad id!" not in json.dumps(entries)
