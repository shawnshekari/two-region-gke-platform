#!/usr/bin/env bash
# Releases a new version of one application with no downtime (blue/green).
#
# The new version is installed next to the running one, one cluster at a time, and is tested
# before any customer sees it. Traffic then moves over in steps. If a step shows errors, all
# traffic goes back to the old version and the script fails.
#
# Usage: scripts/release.sh APPLICATION VERSION [--skip-checks] [-- HELM ARGUMENTS]
# --skip-checks is only for the failure drill, which releases a bad version on purpose.
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

[[ $# -ge 2 ]] || fail "Usage: $0 APPLICATION VERSION [--skip-checks] [-- HELM ARGUMENTS]"
readonly APPLICATION="$1" VERSION="$2"
shift 2
SKIP_CHECKS=false
if [[ "${1:-}" == "--skip-checks" ]]; then
  SKIP_CHECKS=true
  shift
fi
[[ "${1:-}" == "--" ]] && shift
readonly HELM_ARGUMENTS=("$@")
readonly TRAFFIC_STEPS=(10 50 100)
readonly REQUESTS_PER_CHECK=60

require_valid_application "${APPLICATION}"
require_valid_version "${VERSION}"
require_commands kubectl helm jq curl python3

LIVE_SLOT="$(traffic_setting "${APPLICATION}" live)"
NEW_SLOT="$(other_slot "${LIVE_SLOT}")"
readonly LIVE_SLOT NEW_SLOT

# Sends requests and fails if any has a server error or a wrong answer.
# Arguments: a description, and optionally extra curl arguments.
check_answers() {
  local description="$1" answers failures
  shift
  answers="$(for _ in $(seq 1 "${REQUESTS_PER_CHECK}"); do
    curl "${PROBE_ARGUMENTS[@]}" "$@" "${PROBE_URL}" || true
  done)"
  failures="$(grep --count --invert-match '^200 ' <<<"${answers}" || true)"
  if [[ "${failures}" -gt 0 ]]; then
    log_error "${description}: ${failures} of ${REQUESTS_PER_CHECK} requests failed."
    return 1
  fi
  # The version is compared as well as the slot, so that an older version cannot pass as new.
  NEW_VERSION_ANSWERS="$(grep --count --fixed-strings --line-regexp \
    "200 ${NEW_SLOT} ${VERSION}" <<<"${answers}" || true)"
  log_info "${description}: ${REQUESTS_PER_CHECK} requests, no failures," \
    "${NEW_VERSION_ANSWERS} answered by the new version."
}

install_new_version() {
  # An old candidate must stop being reachable before it is replaced.
  change_traffic_everywhere "${APPLICATION}" "candidateWeight=0" "candidate="
  local context live_pods
  for context in "${CONTEXTS[@]}"; do
    live_pods="$(ready_pod_count "${context}" "${APPLICATION}" "${LIVE_SLOT}")"
    [[ "${live_pods}" -ge 1 ]] || fail "The live slot has no ready pods in ${context}."
    # The new slot has to carry the same traffic, so it starts with the same number of pods.
    local wanted_pods=$((live_pods > 2 ? live_pods : 2))
    log_info "Installing ${VERSION} in the ${NEW_SLOT} slot of ${context} with ${wanted_pods} pods."
    install_slot "${context}" "${APPLICATION}" "${NEW_SLOT}" "${VERSION}" "${wanted_pods}" \
      ${HELM_ARGUMENTS[@]+"${HELM_ARGUMENTS[@]}"}
  done
}

# Google needs a few minutes to connect a new slot, and answers preview requests with errors until
# then. The service targets count those errors like any other. So this asks Google about the new
# slot, instead of testing it with requests.
wait_until_new_slot_is_connected() {
  [[ "${TARGET}" == "cloud" ]] || return 0
  local backend="" states="" deadline=$((SECONDS + READY_TIMEOUT_SECONDS))
  log_info "Waiting until Google has connected the ${NEW_SLOT} slot. This takes about five minutes."
  until [[ -n "${states}" ]] && ! grep --quiet --invert-match '^HEALTHY$' <<<"${states}"; do
    ((SECONDS < deadline)) || fail "Google did not connect the ${NEW_SLOT} slot in time. Customers were not affected."
    sleep 10
    backend="$(gcloud compute backend-services list --global --project "${PROJECT_ID}" \
      --filter="name~^gkemcg1-${NAMESPACE}-${APPLICATION}-${NEW_SLOT}-" --format='value(name)' 2>/dev/null)" || backend=""
    [[ -n "${backend}" ]] || continue
    states="$(gcloud compute backend-services get-health "${backend}" --global --project "${PROJECT_ID}" \
      --format=json 2>/dev/null | jq --raw-output '.[].status.healthStatus[]?.healthState')" || states=""
  done
  # The new route still has to reach all of Google's locations.
  sleep "${SETTLE_SECONDS}"
}

# Waits until the load balancer sends preview requests to the new version. Ten answers in a row
# count as ready, even if they are errors, because the next check judges the answers. A broken
# version is then refused at once.
wait_for_preview() {
  local answers_in_a_row=0 deadline=$((SECONDS + READY_TIMEOUT_SECONDS)) answer
  wait_until_new_slot_is_connected
  while ((answers_in_a_row < 10)); do
    ((SECONDS < deadline)) || fail "The preview did not reach ${VERSION} in time. Customers were not affected."
    answer="$(curl "${PROBE_ARGUMENTS[@]}" --header "X-Release-Preview: true" "${PROBE_URL}" || true)"
    if [[ "${answer}" == *" ${NEW_SLOT} ${VERSION}" ]]; then
      answers_in_a_row=$((answers_in_a_row + 1))
    else
      answers_in_a_row=0
      # Not faster, because each failed request uses up some of the error budget.
      sleep 5
    fi
  done
}

check_before_release() {
  change_traffic_everywhere "${APPLICATION}" "candidate=${NEW_SLOT}"
  wait_for_preview
  check_answers "Preview of ${VERSION}" --header "X-Release-Preview: true" ||
    fail "The new version failed its preview. Customers were not affected."
  [[ "${NEW_VERSION_ANSWERS}" -eq "${REQUESTS_PER_CHECK}" ]] ||
    fail "Another version answered some of the preview. Customers were not affected."
  "${REPOSITORY_ROOT}/scripts/check_regression.sh" "${APPLICATION}" \
    --preview --expect-version "${VERSION}" ||
    fail "The new version failed the regression test. Customers were not affected."
}

return_to_old_version() {
  change_traffic_everywhere "${APPLICATION}" "candidateWeight=0"
  fail "$1 All traffic is going back to the old version."
}

# Moves traffic in steps. Google can need five minutes until a step takes effect. Until then only the
# old version answers, and checking it would prove nothing. So a step counts only when the new
# version answers at least half of its planned share.
shift_traffic() {
  local weight deadline
  for weight in "${TRAFFIC_STEPS[@]}"; do
    change_traffic_everywhere "${APPLICATION}" "candidateWeight=${weight}"
    deadline=$((SECONDS + READY_TIMEOUT_SECONDS))
    while true; do
      sleep "${SETTLE_SECONDS}"
      # The failure drill wants the bad version to go live, whatever it answers.
      ! "${SKIP_CHECKS}" || break
      check_answers "${weight}% of traffic on ${VERSION}" || return_to_old_version "The new version failed."
      ((NEW_VERSION_ANSWERS * 200 < weight * REQUESTS_PER_CHECK)) || break
      ((SECONDS < deadline)) || return_to_old_version "The traffic did not move in time."
      log_info "The new version does not get its share yet, so this step is checked again."
    done
  done
}

finish_release() {
  local context
  # Calls inside each cluster move last, one cluster at a time.
  for context in "${CONTEXTS[@]}"; do
    change_traffic "${context}" "${APPLICATION}" "internalSlot=${NEW_SLOT}" \
      "live=${NEW_SLOT}" "candidate=${LIVE_SLOT}" "candidateWeight=0"
  done
  log_info "${APPLICATION} ${VERSION} is live in the ${NEW_SLOT} slot."
  log_info "To undo it, run: scripts/rollback.sh ${APPLICATION}"
  log_info "After 30 minutes, run: scripts/remove_old_version.sh ${APPLICATION}"
}

prepare_probe "${APPLICATION}"
install_new_version
if "${SKIP_CHECKS}"; then
  log_warning "The checks are switched off. This is only for the failure drill."
  change_traffic_everywhere "${APPLICATION}" "candidate=${NEW_SLOT}"
  # Even a bad version must be reachable first. Otherwise the drill would measure the wrong failure.
  wait_for_preview
else
  check_before_release
fi
shift_traffic
finish_release
