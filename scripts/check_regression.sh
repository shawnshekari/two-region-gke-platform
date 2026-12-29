#!/usr/bin/env bash
# Runs the regression test against the live version of both applications, or against one.
# The release script calls it for each new version, before customers can reach it.
# Usage: scripts/check_regression.sh [APPLICATION [REGRESSION TEST ARGUMENTS]]
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_commands kubectl jq python3
selected=("${APPLICATIONS[@]}")
if [[ $# -gt 0 ]]; then
  require_valid_application "$1"
  selected=("$1")
  shift
fi

FOLDER="$(mktemp --directory)"
readonly FOLDER
trap 'rm --recursive --force "${FOLDER}"' EXIT
read_test_key >"${FOLDER}/test-key" || fail "The CI/CD user could not read the test key."
read_api_key >"${FOLDER}/api-key" || fail "The events-api key could not be read."

for application in "${selected[@]}"; do
  result="$(python3 "${REPOSITORY_ROOT}/tests/regression/run_regression.py" "${application}" \
    --base-url "${BASE_URL}" --test-key-file "${FOLDER}/test-key" \
    --api-key-file "${FOLDER}/api-key" ${CERTIFICATE_ARGUMENTS[@]+"${CERTIFICATE_ARGUMENTS[@]}"} "$@")" || {
    log_error "${result}"
    fail "The regression test of ${application} failed."
  }
  log_info "PASS: ${application}: ${result}"
done
