#!/usr/bin/env bash
# Proves that every pod gives the same answers and that no data is lost when pods restart.
# It writes events through the public address, then reads them from each pod directly.
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_no_arguments "$@"
require_commands kubectl helm jq curl
readonly EVENT_COUNT=40
EVENT_TYPE="shared_check_$(date +%s)"
readonly EVENT_TYPE

write_events() {
  local number status
  for number in $(seq 1 "${EVENT_COUNT}"); do
    status="$(curl --silent --max-time 10 --output /dev/null --write-out '%{http_code}' \
      --header "@${PROBE_FOLDER}/header" --json \
      "{\"event_id\":\"$(</proc/sys/kernel/random/uuid)\",\"event_type\":\"${EVENT_TYPE}\",\"payload\":{\"number\":${number}}}" \
      "${BASE_URL}/events")"
    [[ "${status}" == "201" ]] || fail "Event ${number} was not stored. Status: ${status}"
  done
  log_info "Stored ${EVENT_COUNT} events through ${BASE_URL}."
}

# Asks one pod, from inside that pod, for the events. Prints how many it knows and a
# fingerprint of their IDs.
read_events_from_pod() {
  kube "$1" exec "$2" -- python -c "
import hashlib, json, urllib.request
request = urllib.request.Request(
    'http://127.0.0.1:8080/events?limit=100&event_type=${EVENT_TYPE}',
    headers={'X-API-Key': open('/run/secrets/app/api-key').read().strip()})
ids = sorted(event['event_id'] for event in json.load(urllib.request.urlopen(request, timeout=10)))
print(len(ids), hashlib.sha256(''.join(ids).encode()).hexdigest()[:12])"
}

running_pods() {
  kube "$1" get pods --selector "app.kubernetes.io/name=$2" --output json |
    jq --raw-output '.items[] | select(.metadata.deletionTimestamp == null) | .metadata.name'
}

check_events_in_every_pod() {
  local context pod answer pod_count=0 answers=""
  for context in "${CONTEXTS[@]}"; do
    for pod in $(running_pods "${context}" events-api); do
      answer="$(read_events_from_pod "${context}" "${pod}")"
      [[ "${answer}" == "${EVENT_COUNT} "* ]] || fail "${pod} returned '${answer}', not ${EVENT_COUNT} events."
      answers+="${answer}"$'\n'
      pod_count=$((pod_count + 1))
    done
  done
  [[ "${pod_count}" -ge 2 ]] || fail "This check needs at least 2 events-api pods and found ${pod_count}."
  [[ "$(sort --unique <<<"${answers%$'\n'}" | wc --lines)" -eq 1 ]] || fail "The pods disagree: ${answers}"
  log_info "PASS: $1, all ${pod_count} events-api pods return the same ${EVENT_COUNT} events."
}

check_prices_in_every_pod() {
  local folder context pod pod_count=0
  folder="$(mktemp --directory)"
  for context in "${CONTEXTS[@]}"; do
    for pod in $(running_pods "${context}" quotes-api); do
      # All pods are asked at the same time, for long enough to share several seconds.
      kube "${context}" exec "${pod}" -- python -c "
import json, time, urllib.request
for _ in range(20):
    quote = json.load(urllib.request.urlopen('http://127.0.0.1:8080/quote/SCHW', timeout=5))
    print(quote['as_of'], quote['price'])
    time.sleep(0.25)" >"${folder}/${pod}" &
      pod_count=$((pod_count + 1))
    done
  done
  wait
  local shared_seconds disagreements
  shared_seconds="$(for file in "${folder}"/*; do cut --delimiter=' ' --fields=1 "${file}" | sort --unique; done |
    sort | uniq --count | awk -v pods="${pod_count}" '$1 == pods' | wc --lines)"
  disagreements="$(sort --unique "${folder}"/* | cut --delimiter=' ' --fields=1 | uniq --repeated | wc --lines)"
  rm --recursive --force "${folder}"
  [[ "${shared_seconds}" -ge 2 ]] || fail "The pods had only ${shared_seconds} seconds in common, so nothing was proven."
  [[ "${disagreements}" -eq 0 ]] || fail "quotes-api pods gave different prices for the same second."
  log_info "PASS: all ${pod_count} quotes-api pods agree on the price in ${shared_seconds} shared seconds."
}

restart_every_events_pod() {
  local context slot
  for context in "${CONTEXTS[@]}"; do
    slot="$(traffic_setting events-api live)"
    kube "${context}" rollout restart "deployment/events-api-${slot}" >/dev/null
    kube "${context}" rollout status "deployment/events-api-${slot}" --timeout=180s >/dev/null
  done
}

prepare_probe events-api
write_events
check_events_in_every_pod "Before a restart"
check_prices_in_every_pod
restart_every_events_pod
check_events_in_every_pod "After every pod was replaced"
