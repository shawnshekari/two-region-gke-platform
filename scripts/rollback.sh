#!/usr/bin/env bash
# Sends all traffic of one application back to the previous version, which is still running.
# Usage: scripts/rollback.sh APPLICATION
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

[[ $# -eq 1 ]] || fail "Usage: $0 APPLICATION"
readonly APPLICATION="$1"
require_valid_application "${APPLICATION}"
require_commands kubectl helm jq

LIVE_SLOT="$(traffic_setting "${APPLICATION}" live)"
PREVIOUS_SLOT="$(other_slot "${LIVE_SLOT}")"
[[ "$(traffic_setting "${APPLICATION}" candidate)" == "${PREVIOUS_SLOT}" ]] ||
  fail "There is no previous version to go back to. Release the old version again instead."
for context in "${CONTEXTS[@]}"; do
  [[ "$(ready_pod_count "${context}" "${APPLICATION}" "${PREVIOUS_SLOT}")" -ge 1 ]] ||
    fail "The previous version has no ready pods in ${context}, so traffic was not moved."
done

change_traffic_everywhere "${APPLICATION}" "internalSlot=${PREVIOUS_SLOT}" \
  "live=${PREVIOUS_SLOT}" "candidate=${LIVE_SLOT}" "candidateWeight=0"
log_info "All traffic of ${APPLICATION} is back on the ${PREVIOUS_SLOT} slot."
