#!/usr/bin/env bash
# Proves that forbidden things are refused: requests without a key, private pages, network
# connections that no policy allows, and changes to the database structure.
# Each refusal has a matching request that must work, so a broken system cannot pass.
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_local_target
require_no_arguments "$@"
require_commands kubectl helm jq curl
readonly CONTEXT="${CONTEXTS[0]}"

expect_status() {
  local description="$1" expected="$2" actual
  shift 2
  actual="$(curl --silent --max-time 10 --output /dev/null --write-out '%{http_code}' "$@")"
  [[ "${actual}" == "${expected}" ]] || fail "${description}: expected ${expected} and got ${actual}."
  log_info "PASS: ${description} (${actual})."
}

# Tries to open a network connection from a live pod of an application.
can_connect() {
  local application="$1" host="$2" port="$3"
  kube "${CONTEXT}" exec "deployment/${application}-$(traffic_setting "${application}" live)" -- \
    python -c "
import socket, sys
try:
    socket.create_connection(('${host}', ${port}), timeout=3).close()
except OSError as error:
    # A name that cannot be found is a broken test and not a blocked connection.
    sys.exit(2 if isinstance(error, socket.gaierror) else 1)" >/dev/null 2>&1
}
expect_connection() {
  local expected="$1" application="$2" host="$3" port="$4" result=0
  can_connect "${application}" "${host}" "${port}" || result=$?
  [[ "${result}" -le 1 ]] || fail "The connection test from ${application} to ${host} could not run."
  local actual=blocked
  [[ "${result}" -eq 0 ]] && actual=allowed
  [[ "${actual}" == "${expected}" ]] || fail "${application} to ${host}:${port} is ${actual}, not ${expected}."
  log_info "PASS: ${application} to ${host}:${port} is ${actual}."
}

expect_test_key_access() {
  local expected="$1" description="$2" user="$3" actual
  # The command also exits with 1 when the answer is no.
  actual="$(kubectl --context "${CONTEXT}" --namespace ci-cd --as "${user}" \
    auth can-i get secret/test-transactions 2>/dev/null || true)"
  [[ "${actual}" == "${expected}" ]] ||
    fail "May ${description} read the test key? Expected ${expected} and got '${actual}'."
  log_info "PASS: may ${description} read the test key? ${actual}."
}

check_table_change_is_refused() {
  local answer
  answer="$(kube "${CONTEXT}" exec "deployment/events-api-$(traffic_setting events-api live)" -- python -c "
import psycopg
from events_api.settings import EventsSettings
settings = EventsSettings()
with psycopg.connect(settings.connection_string(
        settings.database_user, settings.read_database_password())) as connection:
    connection.execute('SELECT count(*) FROM events')
    try:
        connection.execute('DROP TABLE events')
        print('dropped')
        connection.rollback()
    except psycopg.errors.InsufficientPrivilege:
        print('refused')")"
  [[ "${answer}" == "refused" ]] || fail "The application account could change a table: '${answer}'"
  log_info "PASS: the application's database account can read events but cannot remove the table."
}

prepare_probe events-api
expect_status "events-api with the right key" 200 --header "@${PROBE_FOLDER}/header" "${BASE_URL}/events"
expect_status "events-api without a key" 401 "${BASE_URL}/events"
expect_status "events-api with a wrong key" 401 --header "X-API-Key: wrong" "${BASE_URL}/events"
expect_status "quotes-api needs no key" 200 "${BASE_URL}/quote/SCHW"
expect_status "an unknown ticker is refused" 404 "${BASE_URL}/quote/NONE"
expect_status "a test transaction with a wrong key" 403 --header "X-Test-Key: wrong" "${BASE_URL}/quote/SCHW"
expect_status "the CPU load page is not public" 404 "${BASE_URL}/load"
expect_status "health pages are not public" 404 "${BASE_URL}/health/ready"

expect_test_key_access yes "the CI/CD user" "${CI_CD_USER}"
for application in "${APPLICATIONS[@]}"; do
  expect_test_key_access no "${application}" "system:serviceaccount:${NAMESPACE}:${application}"
done

DATABASE_HOST="$(kube "${CONTEXT}" get deployment "events-api-$(traffic_setting events-api live)" --output json |
  jq --raw-output '.spec.template.spec.containers[0].env[] | select(.name == "DATABASE_HOST").value')"
expect_connection allowed events-api "${DATABASE_HOST}" 5432
expect_connection blocked quotes-api "${DATABASE_HOST}" 5432
expect_connection allowed events-api quotes-api-internal 80
expect_connection blocked quotes-api events-api-internal 80
check_table_change_is_refused
