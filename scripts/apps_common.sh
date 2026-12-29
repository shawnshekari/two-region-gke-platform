#!/usr/bin/env bash
# Settings and helpers for the scripts that deploy, release and test the applications.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

readonly NAMESPACE="apps"
readonly APPLICATIONS=(quotes-api events-api)
readonly CHARTS="${REPOSITORY_ROOT}/deploy/charts"
# Where the applications run. scripts/write_cloud_settings.py writes the same settings for the
# cloud, where the secondary cluster comes first, because it is always changed first.
if [[ "${TARGET}" == "cloud" ]]; then
  [[ -f "${SESSION_FOLDER}/settings.sh" ]] ||
    fail "No cloud session is running. Start one with scripts/session_start.sh."
  # shellcheck source=/dev/null # It only exists during a session.
  source "${SESSION_FOLDER}/settings.sh"
else
  CLUSTER_CONTEXTS="k3d-${CLUSTER_NAME}"
  VALUES_FOLDER="${REPOSITORY_ROOT}/local/values"
  BASE_URL="http://localhost:${LOCAL_HTTP_PORT}"
  # A self-signed certificate that the test programs should trust.
  PUBLIC_CERTIFICATE=""
  # How long the load balancer needs before a changed route is in use everywhere.
  SETTLE_SECONDS=3
  # The longest time that a new version may need until its pods are ready and requests reach it.
  READY_TIMEOUT_SECONDS=90
fi
CERTIFICATE_ARGUMENTS=()
[[ -z "${PUBLIC_CERTIFICATE}" ]] || CERTIFICATE_ARGUMENTS=(--certificate "${PUBLIC_CERTIFICATE}")
# shellcheck disable=SC2034 # The scripts that load this file use it.
readonly CERTIFICATE_ARGUMENTS
read -r -a CONTEXTS <<<"${CLUSTER_CONTEXTS}"

[[ "${#CONTEXTS[@]}" -ge 1 ]] || fail "CLUSTER_CONTEXTS does not name any cluster."
[[ -d "${VALUES_FOLDER}" ]] || fail "VALUES_FOLDER is not a folder: '${VALUES_FOLDER}'."
[[ "${BASE_URL}" =~ ^https?://[^/]+$ ]] ||
  fail "BASE_URL must look like https://example.com, not '${BASE_URL}'."
require_whole_number SETTLE_SECONDS "${SETTLE_SECONDS}" 0 600
require_whole_number READY_TIMEOUT_SECONDS "${READY_TIMEOUT_SECONDS}" 10 1800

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

require_valid_slot() {
  [[ "$1" == "blue" || "$1" == "green" ]] || fail "The slot must be blue or green, not '$1'."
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
  require_valid_application "$1"
  helm_in "${CONTEXTS[0]}" get values traffic --all --output json |
    jq --raw-output --exit-status --arg app "$1" --arg name "$2" '.applications[$app][$name] | tostring'
}

# Changes traffic settings of one application in one cluster, such as: live=green
change_traffic() {
  local context="$1" application="$2" setting
  shift 2
  require_valid_application "${application}"
  [[ $# -ge 1 ]] || fail "change_traffic needs at least one setting."
  local arguments=()
  for setting in "$@"; do
    [[ "${setting}" =~ ^(live|candidate|candidateWeight|internalSlot)=[a-z0-9]*$ ]] ||
      fail "'${setting}' is not a traffic setting."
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
  require_valid_slot "$1"
  if [[ "$1" == "blue" ]]; then echo green; else echo blue; fi
}

# Prints 0 for a slot that is empty. A cluster that cannot be asked is an error, and not a 0.
ready_pod_count() {
  local context="$1" application="$2" slot="$3" ready_pods
  require_valid_application "${application}"
  require_valid_slot "${slot}"
  ready_pods="$(kube "${context}" get deployment "${application}-${slot}" --ignore-not-found \
    --output jsonpath='{.status.readyReplicas}')" ||
    fail "The number of ready pods of ${application}-${slot} could not be read."
  echo "${ready_pods:-0}"
}

# Whether enough pods are ready and all of them run the settings that were installed last. The
# slot may still hold an older version, whose ready pods must not be counted.
slot_is_ready() {
  local context="$1" application="$2" slot="$3" replicas="$4"
  kube "${context}" get deployment "${application}-${slot}" --output json |
    jq --exit-status --argjson wanted "${replicas}" '
      .metadata.generation == .status.observedGeneration
      and (.status.updatedReplicas // 0) == (.status.replicas // 0)
      and (.status.updatedReplicas // 0) >= $wanted
      and (.status.readyReplicas // 0) == (.status.replicas // 0)' >/dev/null
}

# Prints the Helm arguments that choose the image. Google Cloud only runs signed images, and a
# signature belongs to the exact content, so the version is looked up and replaced by its digest.
image_arguments() {
  local application="$1" version="$2" digest
  [[ "${TARGET}" == "cloud" ]] || return 0
  digest="$(gcloud artifacts docker images describe "${IMAGE_REPOSITORY}/${application}:${version}" \
    --project "${PROJECT_ID}" --format='value(image_summary.digest)')" || digest=""
  [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] ||
    fail "${application} ${version} is not published. Run: scripts/publish_images.sh ${version}"
  echo "--set-string image.digest=${digest}"
}

# Installs a version in one slot of one cluster and waits until all of its pods are ready.
install_slot() {
  local context="$1" application="$2" slot="$3" version="$4" replicas="$5"
  shift 5
  require_valid_application "${application}"
  require_valid_slot "${slot}"
  require_valid_version "${version}"
  require_whole_number "The number of pods" "${replicas}" 1 100
  local image attempt attempts=$((READY_TIMEOUT_SECONDS / 2))
  image="$(image_arguments "${application}" "${version}")" || exit 1
  # shellcheck disable=SC2086 # The image is either empty or two separate arguments.
  helm_in "${context}" upgrade "${application}-${slot}" "${CHARTS}/web-service" --install \
    --values "${REPOSITORY_ROOT}/deploy/values/${application}.yaml" \
    --values "${VALUES_FOLDER}/${context}/${application}.yaml" \
    --set-string "releaseSlot=${slot},version=${version}" \
    --set "autoscaling.minReplicas=${replicas}" ${image} \
    --timeout "$((READY_TIMEOUT_SECONDS + 30))s" "$@" >/dev/null || fail "Helm could not install ${application}-${slot}."
  for attempt in $(seq 1 "${attempts}"); do
    slot_is_ready "${context}" "${application}" "${slot}" "${replicas}" && return
    sleep 2
  done
  log_error "The latest problems reported by ${application}-${slot}:"
  kube "${context}" logs --selector "app.kubernetes.io/name=${application},release-slot=${slot}" \
    --tail=200 --prefix 2>/dev/null |
    grep --extended-regexp '"severity": "(WARNING|ERROR|CRITICAL)"' | tail --lines=6 >&2 || true
  fail "${application}-${slot} did not reach ${replicas} ready pods after ${attempt} attempts."
}

# Reads a secret from Secret Manager as the CI/CD user, and not as an administrator, so this also
# proves that the user's access is enough.
read_cloud_secret() {
  gcloud secrets versions access latest --secret "$1" --project "${PROJECT_ID}" \
    --impersonate-service-account "role-ci-cd@${PROJECT_ID}.iam.gserviceaccount.com" 2>/dev/null
}

read_api_key() {
  if [[ "${TARGET}" == "cloud" ]]; then
    read_cloud_secret events-api-key
    return
  fi
  kube "${CONTEXTS[0]}" get secret events-api --output jsonpath='{.data.api-key}' | base64 --decode
}

# Reads the key that marks test transactions. It is read as the CI/CD user, and not as an
# administrator, for the same reason.
readonly CI_CD_USER="system:serviceaccount:ci-cd:ci-cd"
read_test_key() {
  if [[ "${TARGET}" == "cloud" ]]; then
    read_cloud_secret test-transaction-key
  else
    kubectl --context "${CONTEXTS[0]}" --namespace ci-cd --as "${CI_CD_USER}" \
      get secret test-transactions --output jsonpath='{.data.test-key}' | base64 --decode
  fi
}

# Prepares a harmless read-only request in PROBE_ARGUMENTS and PROBE_URL, for use with curl.
# The API key goes into a private file, so that it never appears in a process list.
# shellcheck disable=SC2034 # The scripts that load this file use both variables.
prepare_probe() {
  local application="$1"
  require_valid_application "${application}"
  PROBE_ARGUMENTS=(--silent --max-time 10 --output /dev/null --write-out
    '%{http_code} %header{x-release-slot} %header{x-app-version}\n')
  [[ -z "${PUBLIC_CERTIFICATE}" ]] || PROBE_ARGUMENTS+=(--cacert "${PUBLIC_CERTIFICATE}")
  if [[ "${application}" == "events-api" ]]; then
    PROBE_FOLDER="$(mktemp --directory)"
    trap 'rm --recursive --force "${PROBE_FOLDER}"' EXIT
    {
      printf 'X-API-Key: '
      read_api_key
    } >"${PROBE_FOLDER}/header"
    PROBE_ARGUMENTS+=(--header "@${PROBE_FOLDER}/header")
    PROBE_URL="${BASE_URL}/events?limit=1"
  else
    PROBE_URL="${BASE_URL}/quote/SCHW"
  fi
}
