#!/usr/bin/env bash
# Shared settings and helpers for all scripts. Other scripts load this file with
# "source", so that logging, error handling and cluster settings are the same everywhere.
set -Eeuo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPOSITORY_ROOT
readonly CLUSTER_NAME="schwab-test"
# shellcheck disable=SC2034 # Used by the scripts that load this file.
readonly LOCAL_HTTP_PORT="8082"

# Which clusters the scripts work on: "local" or "cloud". The cloud must be asked for each time.
# Scripts that a script starts work on the same clusters.
export TARGET="${TARGET:-local}"
readonly TARGET
# scripts/session_start.sh puts everything about a running cloud session in this folder.
readonly SESSION_FOLDER="${REPOSITORY_ROOT}/session"

# A separate kubectl settings file for each target. The default file may point at the clusters of
# another project, and nothing in these scripts should ever be able to reach those by accident.
case "${TARGET}" in
  local) KUBECONFIG="${REPOSITORY_ROOT}/local/${CLUSTER_NAME}.kubeconfig" ;;
  cloud) KUBECONFIG="${SESSION_FOLDER}/clusters.kubeconfig" ;;
  *)
    echo "TARGET must be local or cloud, not '${TARGET}'." >&2
    exit 1
    ;;
esac
export KUBECONFIG

# k3d speaks to podman through its Docker-compatible socket and needs both variables.
# They are set here even if the caller has others, because another engine will not work.
PODMAN_SOCKET="/run/user/$(id -u)/podman/podman.sock"
readonly PODMAN_SOCKET
export DOCKER_HOST="unix://${PODMAN_SOCKET}"
export DOCKER_SOCK="${PODMAN_SOCKET}"

log() {
  local level="$1"
  shift
  printf '%s %-7s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${level}" "$*" >&2
}
log_info() { log INFO "$@"; }
log_warning() { log WARNING "$@"; }
log_error() { log ERROR "$@"; }

fail() {
  log_error "$@"
  exit 1
}

# Report the exact command that failed, so that no script ever stops without a reason.
trap 'log_error "Command failed at ${BASH_SOURCE[0]}:${LINENO}: ${BASH_COMMAND}"' ERR

require_commands() {
  local command_name
  for command_name in "$@"; do
    command -v "${command_name}" >/dev/null || fail "'${command_name}' is not installed."
  done
}

require_podman_socket() {
  [[ -S "${PODMAN_SOCKET}" ]] ||
    fail "The podman socket is missing. Run: systemctl --user enable --now podman.socket"
}

# Refuses a setting that is not a whole number within a range.
require_whole_number() {
  local name="$1" value="$2" lowest="$3" highest="$4"
  # 10# stops a leading zero from being read as an octal number.
  if [[ ! "${value}" =~ ^[0-9]{1,9}$ ]] || ((10#${value} < lowest || 10#${value} > highest)); then
    fail "${name} must be a whole number from ${lowest} to ${highest}, not '${value}'."
  fi
}

require_local_target() {
  [[ "${TARGET}" == "local" ]] || fail "$0 only works on the local test cluster."
}

# Refuses arguments that a script does not use, because they are probably a mistake.
require_no_arguments() {
  [[ $# -eq 0 ]] || fail "$0 takes no arguments, but was given: $*"
}

cluster_exists() {
  k3d cluster list --output json |
    jq --exit-status --arg name "${CLUSTER_NAME}" 'any(.[]; .name == $name)' >/dev/null
}
