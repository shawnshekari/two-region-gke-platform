#!/usr/bin/env bash
# Settings and helpers for the scripts that deploy, release and test the applications.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

readonly NAMESPACE="apps"
readonly APPLICATIONS=(quotes-api events-api)
readonly CHARTS="${REPOSITORY_ROOT}/deploy/charts"
# The defaults are for the local test cluster. Setting these variables points the same scripts
# at other clusters. List the secondary cluster first, because it is always changed first.
CLUSTER_CONTEXTS="${CLUSTER_CONTEXTS:-k3d-${CLUSTER_NAME}}"
VALUES_FOLDER="${VALUES_FOLDER:-${REPOSITORY_ROOT}/local/values}"
BASE_URL="${BASE_URL:-http://localhost:${LOCAL_HTTP_PORT}}"
read -r -a CONTEXTS <<<"${CLUSTER_CONTEXTS}"

require_valid_application() {
  local application
  for application in "${APPLICATIONS[@]}"; do
    [[ "$1" == "${application}" ]] && return
  done
  fail "Unknown application '$1'. Choose one of: ${APPLICATIONS[*]}"
}

require_valid_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "The version must look like 1.2.3, not '$1'."
}

# Runs kubectl or Helm in the applications' namespace of one cluster.
kube() {
  local context="$1"
  shift
  kubectl --context "${context}" --namespace "${NAMESPACE}" "$@"
}
helm_in() {
  local context="$1"
  shift
  helm --kube-context "${context}" --namespace "${NAMESPACE}" "$@"
}

# Reads one traffic setting, such as: traffic_setting quotes-api live
traffic_setting() {
  helm_in "${CONTEXTS[0]}" get values traffic --all --output json |
    jq --raw-output --exit-status --arg app "$1" --arg name "$2" '.applications[$app][$name] | tostring'
}

# Changes traffic settings of one application in one cluster, such as: live=green
change_traffic() {
  local context="$1" application="$2" setting
  shift 2
  local arguments=()
  for setting in "$@"; do
    arguments+=(--set "applications.${application}.${setting}")
  done
  helm_in "${context}" upgrade traffic "${CHARTS}/traffic" --reset-then-reuse-values \
    "${arguments[@]}" >/dev/null
}
change_traffic_everywhere() {
  local context
  for context in "${CONTEXTS[@]}"; do
    change_traffic "${context}" "$@"
  done
}

other_slot() {
  if [[ "$1" == "blue" ]]; then echo green; else echo blue; fi
}

ready_pod_count() {
  local context="$1" application="$2" slot="$3"
  kube "${context}" get deployment "${application}-${slot}" --ignore-not-found \
    --output jsonpath='{.status.readyReplicas}' | grep . || echo 0
}

# Installs a version in one slot of one cluster and waits until all of its pods are ready.
install_slot() {
  local context="$1" application="$2" slot="$3" version="$4" replicas="$5"
  shift 5
  helm_in "${context}" upgrade "${application}-${slot}" "${CHARTS}/web-service" --install \
    --values "${REPOSITORY_ROOT}/deploy/values/${application}.yaml" \
    --values "${VALUES_FOLDER}/${application}.yaml" \
    --set-string "releaseSlot=${slot},version=${version}" \
    --set "autoscaling.minReplicas=${replicas}" \
    --timeout 120s "$@" >/dev/null || fail "Helm could not install ${application}-${slot}."
  local attempt
  for attempt in $(seq 1 45); do
    [[ "$(ready_pod_count "${context}" "${application}" "${slot}")" -ge "${replicas}" ]] && return
    sleep 2
  done
  log_error "The latest problems reported by ${application}-${slot}:"
  kube "${context}" logs --selector "app.kubernetes.io/name=${application},release-slot=${slot}" \
    --tail=200 --prefix 2>/dev/null |
    grep --extended-regexp '"severity": "(WARNING|ERROR|CRITICAL)"' | tail --lines=6 >&2 || true
  fail "${application}-${slot} did not reach ${replicas} ready pods after ${attempt} attempts."
}

# Prepares a harmless read-only request in PROBE_ARGUMENTS and PROBE_URL, for use with curl.
# The API key goes into a private file, so that it never appears in a process list.
# shellcheck disable=SC2034 # The scripts that load this file use both variables.
prepare_probe() {
  local application="$1"
  PROBE_ARGUMENTS=(--silent --max-time 10 --output /dev/null --write-out
    '%{http_code} %header{x-release-slot} %header{x-app-version}\n')
  if [[ "${application}" == "events-api" ]]; then
    PROBE_FOLDER="$(mktemp --directory)"
    trap 'rm --recursive --force "${PROBE_FOLDER}"' EXIT
    {
      printf 'X-API-Key: '
      kube "${CONTEXTS[0]}" get secret events-api --output jsonpath='{.data.api-key}' | base64 --decode
    } >"${PROBE_FOLDER}/header"
    PROBE_ARGUMENTS+=(--header "@${PROBE_FOLDER}/header")
    PROBE_URL="${BASE_URL}/events?limit=1"
  else
    PROBE_URL="${BASE_URL}/quote/SCHW"
  fi
}
