#!/bin/sh
# Runs once, when a new local Postgres starts for the first time. It creates the account
# that prepares the schema. Like its Cloud SQL counterpart, the account is not a superuser,
# so missing permissions show up locally and not for the first time in GCP.
set -eu
migration_password="$(cat /run/secrets/postgres/migration-password)"
if [ -z "${migration_password}" ]; then
  echo "The migration password is empty." >&2
  exit 1
fi
psql --set=ON_ERROR_STOP=1 --username "${POSTGRES_USER:-postgres}" --dbname "${POSTGRES_DB}" \
  --set=migration_password="${migration_password}" <<'SQL'
CREATE ROLE events_migrations LOGIN CREATEROLE PASSWORD :'migration_password';
ALTER DATABASE events OWNER TO events_migrations;
REVOKE CONNECT ON DATABASE events FROM PUBLIC;
SQL
