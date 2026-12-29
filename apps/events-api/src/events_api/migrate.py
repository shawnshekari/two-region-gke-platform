"""Prepares the database. A Kubernetes Job runs it before each release of events-api.

It creates the application's limited account and applies any new schema files, each of them
once. Both clusters may run it at the same time, so it takes a database lock first.

Old and new versions of the service run side by side during a release. A schema file must
therefore only add things. Removing something waits until no running version uses it.
"""

import logging
import sys
from importlib import resources

import psycopg
from psycopg import sql
from service_common.connectivity import Dependency, check_dependencies
from service_common.logging_setup import configure_logging, configure_startup_logging
from service_common.settings import load_settings

from events_api.settings import MigrationSettings

logger = logging.getLogger(__name__)

# Any fixed number works, as long as nothing else in this database uses the same one.
MIGRATION_LOCK_ID = 7_301_990


def _prepare_application_account(
    connection: psycopg.Connection, settings: MigrationSettings
) -> None:
    """Create the account, or update its password if it already exists."""
    user = sql.Identifier(settings.application_user)
    # The database logs statements like the one below. Only a one-way hash of the password is sent,
    # so the password itself never appears in a log.
    password_hash = connection.pgconn.encrypt_password(
        settings.read_application_password().encode(),
        settings.application_user.encode(),
        b"scram-sha-256",
    )
    exists = connection.execute(
        "SELECT 1 FROM pg_roles WHERE rolname = %s", (settings.application_user,)
    ).fetchone()
    action = sql.SQL("ALTER" if exists else "CREATE")
    password = sql.Literal(password_hash.decode())
    connection.execute(sql.SQL("{} ROLE {} LOGIN PASSWORD {}").format(action, user, password))


def _apply_schema_files(connection: psycopg.Connection) -> None:
    """Run each schema file that this database has not seen yet, in order of its name."""
    connection.execute(
        "CREATE TABLE IF NOT EXISTS schema_migrations ("
        "file_name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"
    )
    applied = {row[0] for row in connection.execute("SELECT file_name FROM schema_migrations")}
    folder = resources.files("events_api") / "migrations"
    for file in sorted(folder.iterdir(), key=lambda item: item.name):
        if not file.name.endswith(".sql") or file.name in applied:
            continue
        logger.info("Applying schema file %s", file.name)
        connection.execute(file.read_text(encoding="utf-8").encode())
        connection.execute("INSERT INTO schema_migrations (file_name) VALUES (%s)", (file.name,))


def migrate(settings: MigrationSettings) -> None:
    """Apply everything in one transaction, so that a failure changes nothing."""
    connection_string = settings.connection_string(
        settings.migration_user, settings.read_migration_password()
    )
    with psycopg.connect(connection_string) as connection:
        connection.execute("SELECT pg_advisory_xact_lock(%s)", (MIGRATION_LOCK_ID,))
        _prepare_application_account(connection, settings)
        _apply_schema_files(connection)
        # The application may connect, read events and add events. It cannot change, delete or
        # restructure anything.
        user = sql.Identifier(settings.application_user)
        database = sql.Identifier(settings.database_name)
        connection.execute(sql.SQL("GRANT CONNECT ON DATABASE {} TO {}").format(database, user))
        connection.execute(sql.SQL("GRANT SELECT, INSERT ON events TO {}").format(user))
    logger.info("The database is ready")


def main() -> None:
    configure_startup_logging("events-api-migrations")
    settings = load_settings(MigrationSettings)
    configure_logging(settings)
    # A new pod is blocked until its network rules have loaded, so wait for the database first.
    database = Dependency("database", settings.database_host, settings.database_port, required=True)
    if not all(check_dependencies([database], settings.startup_check_retry_seconds).values()):
        sys.exit(1)
    try:
        migrate(settings)
    except psycopg.Error:
        logger.exception("The database could not be prepared")
        sys.exit(1)


if __name__ == "__main__":
    main()
