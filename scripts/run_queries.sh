#!/usr/bin/env bash
# Runs every query in queries/ against BigQuery and saves each result in queries/results/.
# Usage: scripts/run_queries.sh PROJECT_ID
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

[[ $# -eq 1 ]] || fail "Usage: $0 PROJECT_ID"
readonly PROJECT="$1"
[[ "${PROJECT}" =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] || fail "'${PROJECT}' is not a valid project ID."
require_commands bq
readonly RESULTS="${REPOSITORY_ROOT}/queries/results"
# A mistake in a query cannot cost more than about one US cent.
readonly MAXIMUM_BYTES=1000000000

run_query() {
  local file="$1" name result
  name="$(basename "${file}" .sql)"
  result="$(bq --project_id="${PROJECT}" --quiet --headless query --use_legacy_sql=false \
    --maximum_bytes_billed="${MAXIMUM_BYTES}" --max_rows=100 --format=pretty <"${file}" 2>&1)" ||
    fail "${name} failed: ${result}"
  [[ -n "${result}" ]] || fail "${name} returned no rows."
  printf '%s\n' "${result}" >"${RESULTS}/${name}.txt"
  log_info "PASS: ${name} returned rows."
}

mkdir -p "${RESULTS}"
# The queries do not depend on each other, so they run at the same time.
queries=()
for file in "${REPOSITORY_ROOT}"/queries/*.sql; do
  run_query "${file}" &
  queries+=($!)
done
failures=0
for query in "${queries[@]}"; do
  wait "${query}" || failures=$((failures + 1))
done
[[ "${failures}" -eq 0 ]] || fail "${failures} of ${#queries[@]} queries did not work."
