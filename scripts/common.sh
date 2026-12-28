#!/usr/bin/env bash
# Shared settings and helpers for the local scripts. Other scripts load this file with
# "source", so that logging, error handling and cluster settings are the same everywhere.
set -Eeuo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export REPOSITORY_ROOT
readonly CLUSTER_NAME="schwab-test"
# shellcheck disable=SC2034 # Used by the scripts that load this file.
readonly LOCAL_HTTP_PORT="8082"

# A separate kubectl settings file. The default one may point at a real cloud cluster, and
# nothing in these scripts should ever be able to reach that by accident.
export KUBECONFIG="${REPOSITORY_ROOT}/local/${CLUSTER_NAME}.kubeconfig"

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

cluster_exists() {
  k3d cluster list --output json |
    jq --exit-status --arg name "${CLUSTER_NAME}" 'any(.[]; .name == $name)' >/dev/null
}
