#!/usr/bin/env bash
# Proves that quotes-api gets more pods when it is busy. It creates CPU load from inside the
# cluster, because the load page is not public.
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_local_target
require_no_arguments "$@"
require_commands kubectl helm jq
readonly CONTEXT="${CONTEXTS[0]}"
SLOT="$(traffic_setting quotes-api live)"
readonly SLOT
readonly LOAD_SECONDS=90

pods_before="$(ready_pod_count "${CONTEXT}" quotes-api "${SLOT}")"
[[ "${pods_before}" -lt 4 ]] || fail "quotes-api already has the maximum number of pods. Try again in a few minutes."

log_info "Creating CPU load. quotes-api has ${pods_before} ready pods."
load_log="$(mktemp)"
kube "${CONTEXT}" exec "deployment/events-api-$(traffic_setting events-api live)" -- python -c "
import threading, time, urllib.request
finish_at = time.monotonic() + ${LOAD_SECONDS}
def create_load():
    while time.monotonic() < finish_at:
        try:
            urllib.request.urlopen('http://quotes-api-internal/load?seconds=5', timeout=30).read()
        except OSError:
            time.sleep(1)
for _ in range(6):
    threading.Thread(target=create_load).start()" >"${load_log}" 2>&1 &
load_process=$!
trap 'kill "${load_process}" 2>/dev/null || true; rm --force "${load_log}"' EXIT

started_at="${SECONDS}"
while [[ $((SECONDS - started_at)) -lt "${LOAD_SECONDS}" ]]; do
  pods_now="$(ready_pod_count "${CONTEXT}" quotes-api "${SLOT}")"
  if [[ "${pods_now}" -gt "${pods_before}" ]]; then
    log_info "PASS: quotes-api grew from ${pods_before} to ${pods_now} ready pods in $((SECONDS - started_at)) seconds."
    exit 0
  fi
  kill -0 "${load_process}" 2>/dev/null || fail "The CPU load stopped before any pods were added: $(<"${load_log}")"
  sleep 2
done
kube "${CONTEXT}" describe hpa "quotes-api-${SLOT}" >&2
fail "quotes-api still has ${pods_before} pods after ${LOAD_SECONDS} seconds of load."
