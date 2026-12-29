#!/usr/bin/env bash
# Proves that releases and rollbacks fail no requests. Requests arrive at a steady rate while
# each application is released and rolled back, and while a bad version is refused.
# Usage: scripts/check_release.sh NEW_VERSION   (its images must already be in the cluster)
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

[[ $# -eq 1 ]] || fail "Usage: $0 NEW_VERSION"
readonly VERSION="$1"
require_valid_version "${VERSION}"
require_commands kubectl helm jq curl python3
readonly REQUESTS_PER_SECOND="${REQUESTS_PER_SECOND:-50}"
require_whole_number REQUESTS_PER_SECOND "${REQUESTS_PER_SECOND}" 1 500
readonly SCRIPTS="${REPOSITORY_ROOT}/scripts"

prepare_probe events-api
cut --delimiter=' ' --fields=2 "${PROBE_FOLDER}/header" >"${PROBE_FOLDER}/key"
log_info "Sending ${REQUESTS_PER_SECOND} requests per second to both applications."
python3 "${SCRIPTS}/steady_traffic.py" "${BASE_URL}/quote/SCHW" "${BASE_URL}/events?limit=5" \
  --rate "${REQUESTS_PER_SECOND}" --seconds 900 --stop-file "${PROBE_FOLDER}/stop" \
  --api-key-file "${PROBE_FOLDER}/key" ${CERTIFICATE_ARGUMENTS[@]+"${CERTIFICATE_ARGUMENTS[@]}"} >"${PROBE_FOLDER}/report.json" &
traffic_process=$!
trap 'touch "${PROBE_FOLDER}/stop"; wait "${traffic_process}" || true; rm --recursive --force "${PROBE_FOLDER}"' EXIT

for application in "${APPLICATIONS[@]}"; do
  "${SCRIPTS}/release.sh" "${application}" "${VERSION}"
  "${SCRIPTS}/rollback.sh" "${application}"
  "${SCRIPTS}/remove_old_version.sh" "${application}"
done

log_info "Trying to release a version that always fails. It must be refused."
if "${SCRIPTS}/release.sh" quotes-api "${VERSION}" -- --set-string settings.FAULT_RATE=1; then
  fail "The bad version was released."
fi
log_info "PASS: the bad version was refused."
"${SCRIPTS}/remove_old_version.sh" quotes-api

touch "${PROBE_FOLDER}/stop"
traffic_result=0
wait "${traffic_process}" || traffic_result=$?
cat "${PROBE_FOLDER}/report.json"
[[ "${traffic_result}" -eq 0 ]] || fail "Some requests failed during the releases."
[[ "$(jq '.answered_by | keys | map(select(endswith(" '"${VERSION}"'"))) | length' "${PROBE_FOLDER}/report.json")" -ge 1 ]] ||
  fail "The new version never answered, so nothing was proven."
log_info "PASS: no request failed during two releases, two rollbacks and one refused release."
