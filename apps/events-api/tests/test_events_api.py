"""Checks events-api against a real Postgres database."""

import socket
import uuid
from datetime import UTC, datetime
from decimal import Decimal

import httpx
import psycopg
import pytest
from events_api import migrate as migrate_module
from events_api.application import create_application
from events_api.migrate import migrate
from events_api.quotes_client import QuotesClient
from events_api.settings import EventsSettings
from events_api.storage import EventStorage
from fastapi.testclient import TestClient
from psycopg import sql
from pydantic import ValidationError


def new_event(**changes: object) -> dict[str, object]:
    return {"event_id": str(uuid.uuid4()), "event_type": "trade", "payload": {"n": 1}} | changes


def test_an_event_can_be_stored_and_read_back(client: TestClient) -> None:
    event = new_event(event_type="stored_event")
    created = client.post("/events", json=event)
    assert created.status_code == 201
    assert created.json()["received_by_cluster"] == "cluster-one"
    [found] = client.get("/events", params={"event_type": "stored_event"}).json()
    assert found["event_id"] == event["event_id"]
    assert client.get("/events/stats").json()["events_by_type"]["stored_event"] == 1


def test_repeating_an_event_stores_it_once(client: TestClient) -> None:
    event = new_event(event_type="repeated_event")
    assert client.post("/events", json=event).status_code == 201
    assert client.post("/events", json=event).status_code == 200
    assert client.get("/events/stats").json()["events_by_type"]["repeated_event"] == 1


def test_reusing_an_id_for_a_different_event_is_refused(client: TestClient) -> None:
    event = new_event()
    client.post("/events", json=event)
    assert client.post("/events", json=event | {"payload": {"n": 2}}).status_code == 409


def test_customers_never_see_test_events(client: TestClient, test_key_header) -> None:
    event = new_event(event_type="regression_event")
    created = client.post("/events", json=event, headers=test_key_header)
    assert created.json()["is_test"] is True
    query = {"event_type": "regression_event"}
    assert client.get("/events", params=query).json() == []
    assert "regression_event" not in client.get("/events/stats").json()["events_by_type"]
    [seen_by_test] = client.get("/events", params=query, headers=test_key_header).json()
    assert seen_by_test["event_id"] == event["event_id"]
    # A customer who happens to use the same ID must not be given the test event.
    assert client.post("/events", json=event).status_code == 409


def test_the_test_key_is_passed_on_to_quotes_api(
    client: TestClient, test_key_header, monkeypatch: pytest.MonkeyPatch
) -> None:
    received: list[dict[str, str]] = []

    def get(*_arguments, headers: dict[str, str], **_options) -> httpx.Response:
        received.append(headers)
        return httpx.Response(404, request=httpx.Request("GET", "http://quotes-api"))

    monkeypatch.setattr(httpx.Client, "get", get)
    client.post("/events", json=new_event(symbol="SCHW"), headers=test_key_header)
    client.post("/events", json=new_event(symbol="SCHW"))
    assert received[0]["X-Test-Key"] == test_key_header["X-Test-Key"]
    assert "X-Test-Key" not in received[1]


def test_two_instances_share_the_same_data(client: TestClient, settings: EventsSettings) -> None:
    other_settings = settings.model_copy(update={"cluster_name": "cluster-two"})
    with TestClient(create_application(other_settings), headers=client.headers) as other:
        event = new_event(event_type="shared_event")
        client.post("/events", json=event)
        [seen] = other.get("/events", params={"event_type": "shared_event"}).json()
    assert seen["event_id"] == event["event_id"]
    assert seen["received_by_cluster"] == "cluster-one"


def test_event_is_kept_when_quotes_are_unavailable(
    client: TestClient, caplog: pytest.LogCaptureFixture
) -> None:
    response = client.post("/events", json=new_event(symbol="SCHW"))
    assert response.status_code == 201
    assert response.json()["quote_price"] is None
    assert "stored without one" in caplog.text


def test_quote_is_stored_with_the_event(
    client: TestClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    quote = (Decimal("71.25"), datetime(2026, 12, 28, tzinfo=UTC))
    monkeypatch.setattr(QuotesClient, "fetch", lambda _self, _symbol: quote)
    assert client.post("/events", json=new_event(symbol="SCHW")).json()["quote_price"] == "71.25"


def test_event_with_an_unknown_symbol_is_kept(
    client: TestClient, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    not_found = httpx.Response(404, request=httpx.Request("GET", "http://quotes-api/quote/NONE"))
    monkeypatch.setattr(httpx.Client, "get", lambda *_arguments, **_options: not_found)
    # The test sends a POST, so replacing GET only affects the call to quotes-api.
    response = client.post("/events", json=new_event(symbol="NONE"))
    assert response.status_code == 201
    assert response.json()["quote_price"] is None
    assert "does not know this symbol" in caplog.text


@pytest.mark.parametrize("method_and_path", ["GET /events", "GET /events/stats", "POST /events"])
@pytest.mark.parametrize("key", [None, "wrong-key", "wröng-key"])
def test_a_valid_api_key_is_required(client: TestClient, method_and_path: str, key) -> None:
    method, path = method_and_path.split()
    client.headers.pop("X-API-Key")
    headers = {} if key is None else {"X-API-Key": key.encode()}
    # The body is invalid on purpose: a caller without a key must not learn what is valid.
    response = client.request(method, path, json={"wrong": True}, headers=headers)
    assert response.status_code == 401


@pytest.mark.parametrize(
    "changes",
    [
        {"event_id": "not-a-uuid"},
        {"event_type": "Has Spaces"},
        {"symbol": "toolong"},
        {"unknown_field": 1},
        {"payload": {"text": "x" * 20_000}},
        {"payload": {"text": "null \x00 character"}},
    ],
)
def test_bad_events_are_rejected(client: TestClient, changes: dict[str, object]) -> None:
    assert client.post("/events", json=new_event(**changes)).status_code == 422


@pytest.mark.parametrize("limit", [0, 101])
def test_list_limit_is_checked(client: TestClient, limit: int) -> None:
    assert client.get("/events", params={"limit": limit}).status_code == 422


def test_health_needs_no_key_and_reports_the_database(
    client: TestClient, settings: EventsSettings
) -> None:
    client.headers.pop("X-API-Key")
    assert client.get("/health/ready").status_code == 200
    without_database = settings.model_copy(update={"database_port": 9})
    with TestClient(create_application(without_database)) as broken:
        assert broken.get("/health/ready").status_code == 503
        # A database outage must not make Kubernetes restart the pods.
        assert broken.get("/health/live").status_code == 200


def test_database_outage_gives_a_clear_answer(client: TestClient, settings: EventsSettings) -> None:
    without_database = settings.model_copy(update={"database_port": 9})
    with TestClient(create_application(without_database), headers=client.headers) as broken:
        response = broken.get("/events")
    assert response.status_code == 503
    assert response.headers["retry-after"] == "5"


def test_schema_job_can_run_again(migration_settings) -> None:
    migrate(migration_settings)


def test_schema_job_never_sends_the_password_itself(
    migration_settings, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The database logs statements, so a password in a statement would end up in the logs.
    real_execute = psycopg.Connection.execute
    statements: list[str] = []

    def execute(connection, query, *arguments, **options):
        text = query.as_string(connection) if isinstance(query, sql.Composable) else str(query)
        statements.append(text)
        return real_execute(connection, query, *arguments, **options)

    monkeypatch.setattr(psycopg.Connection, "execute", execute)
    migrate(migration_settings)
    account_statement = next(text for text in statements if "PASSWORD" in text)
    assert "SCRAM-SHA-256$" in account_statement
    assert not any(migration_settings.read_application_password() in text for text in statements)


def test_schema_job_waits_for_a_database_that_is_not_reachable_yet(
    migration_settings, monkeypatch: pytest.MonkeyPatch
) -> None:
    real_connect = socket.create_connection
    refusals = iter([ConnectionRefusedError("rules not loaded yet")] * 2)

    def connect(*arguments, **options):
        if error := next(refusals, None):
            raise error
        return real_connect(*arguments, **options)

    settings = migration_settings.model_copy(update={"startup_check_retry_seconds": 5})
    monkeypatch.setattr(migrate_module, "load_settings", lambda _settings_class: settings)
    monkeypatch.setattr(socket, "create_connection", connect)
    migrate_module.main()


def test_schema_job_fails_when_the_database_stays_unreachable(
    migration_settings, monkeypatch: pytest.MonkeyPatch
) -> None:
    settings = migration_settings.model_copy(update={"database_port": 9})
    monkeypatch.setattr(migrate_module, "load_settings", lambda _settings_class: settings)
    with pytest.raises(SystemExit) as stopped:
        migrate_module.main()
    assert stopped.value.code == 1


@pytest.mark.parametrize(
    "statement",
    [
        "ALTER TABLE events ADD COLUMN extra text",
        "DROP TABLE events",
        "DELETE FROM events",
        "UPDATE events SET event_type = 'changed'",
        "CREATE TABLE other (id int)",
    ],
)
def test_application_account_cannot_change_or_delete(
    application_connection: psycopg.Connection, statement: str
) -> None:
    with pytest.raises(psycopg.errors.InsufficientPrivilege):
        application_connection.execute(statement)


def test_missing_or_short_secrets_are_refused(settings: EventsSettings, tmp_path) -> None:
    short_secret = tmp_path / "short"
    short_secret.write_text("short")
    for path in (short_secret, tmp_path / "missing"):
        with pytest.raises(ValidationError):
            EventsSettings(**settings.model_dump() | {"api_key_file": path})


@pytest.mark.parametrize("price", ["NaN", "-1", "0", "Infinity", "not a price"])
def test_an_unusable_price_is_never_stored(
    price: str,
    client: TestClient,
    monkeypatch: pytest.MonkeyPatch,
    caplog: pytest.LogCaptureFixture,
) -> None:
    answer = httpx.Response(
        200,
        json={"price": price, "as_of": "2026-01-01T00:00:00Z"},
        request=httpx.Request("GET", "http://quotes-api"),
    )
    monkeypatch.setattr(httpx.Client, "get", lambda *_arguments, **_options: answer)
    response = client.post("/events", json=new_event(symbol="SCHW"))
    assert response.status_code == 201
    assert response.json()["quote_price"] is None
    assert "No quote was available" in caplog.text


@pytest.mark.parametrize("limit", [0, 101])
def test_storage_checks_its_own_limit(client: TestClient, limit: int) -> None:
    # The web layer refuses this first. The database layer must not depend on that.
    assert client.get("/events", params={"limit": limit}).status_code == 422
    storage = object.__new__(EventStorage)
    with pytest.raises(ValueError, match="limit must be"):
        storage.latest(limit, None, is_test=False)
