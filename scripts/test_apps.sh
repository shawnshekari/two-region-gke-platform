#!/usr/bin/env bash
# Checks the style of both services and runs their tests. The events-api tests use a real,
# temporary Postgres that is prepared in the same way as the one in the local cluster.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

require_no_arguments "$@"
require_commands uv podman openssl
readonly DATABASE_CONTAINER="schwab-test-database-$$"
SECRETS_FOLDER="$(mktemp --directory)"
readonly SECRETS_FOLDER

clean_up() {
  podman rm --force --time 0 "${DATABASE_CONTAINER}" >/dev/null 2>&1 || true
  rm --recursive --force "${SECRETS_FOLDER}"
}
trap clean_up EXIT

TEST_MIGRATION_PASSWORD="$(openssl rand -hex 16)"
export TEST_MIGRATION_PASSWORD
printf '%s' "${TEST_MIGRATION_PASSWORD}" >"${SECRETS_FOLDER}/migration-password"
chmod -R a+rX "${SECRETS_FOLDER}"

log_info "Starting a temporary Postgres."
podman run --detach --name "${DATABASE_CONTAINER}" --publish 127.0.0.1::5432 \
  --env POSTGRES_DB=events --env POSTGRES_PASSWORD="$(openssl rand -hex 16)" \
  --volume "${SECRETS_FOLDER}:/run/secrets/postgres:ro" \
  --volume "${REPOSITORY_ROOT}/local/postgres-init.sh:/docker-entrypoint-initdb.d/init.sh:ro" \
  docker.io/library/postgres:17-alpine >/dev/null
TEST_DATABASE_PORT="$(podman port "${DATABASE_CONTAINER}" 5432/tcp | cut --delimiter=: --fields=2)"
export TEST_DATABASE_PORT

for attempt in $(seq 1 60); do
  # Over the network, because during setup Postgres only listens on a local socket.
  podman exec "${DATABASE_CONTAINER}" pg_isready --quiet --host 127.0.0.1 && break
  [[ "${attempt}" -lt 60 ]] || fail "The temporary Postgres did not start."
  sleep 0.5
done

cd "${REPOSITORY_ROOT}/apps"
uv sync --quiet --frozen --all-packages
log_info "Checking code style."
# The Python files outside this folder follow the same rules.
uv run --frozen ruff check --config pyproject.toml . ../tests ../scripts
uv run --frozen ruff format --check --config pyproject.toml . ../tests ../scripts
log_info "Running the tests."
# The two groups share nothing, so they run at the same time.
uv run --frozen pytest --quiet events-api/tests >"${SECRETS_FOLDER}/events.log" 2>&1 &
events_tests=$!
other_result=0
uv run --frozen pytest --quiet service-common/tests quotes-api/tests || other_result=$?
events_result=0
wait "${events_tests}" || events_result=$?
cat "${SECRETS_FOLDER}/events.log"
[[ "${other_result}" -eq 0 && "${events_result}" -eq 0 ]] || fail "Some tests failed."
log_info "All tests passed."
