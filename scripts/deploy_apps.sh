#!/usr/bin/env bash
# Installs both applications for the first time, in the blue slot of every cluster.
# Use scripts/release.sh for every later version.
# Usage: scripts/deploy_apps.sh 1.2.3
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

[[ $# -eq 1 ]] || fail "Usage: $0 VERSION"
readonly VERSION="$1"
require_valid_version "${VERSION}"
require_commands kubectl helm jq

for context in "${CONTEXTS[@]}"; do
  if helm_in "${context}" status traffic >/dev/null 2>&1; then
    fail "The applications are already installed in ${context}. Use scripts/release.sh instead."
  fi
done
for context in "${CONTEXTS[@]}"; do
  log_info "Installing traffic rules and both applications in ${context}."
  helm_in "${context}" install traffic "${CHARTS}/traffic" --values "${VALUES_FOLDER}/${context}/traffic.yaml" >/dev/null
  # Both start at the same time. events-api works without quotes-api, so the order is free.
  installations=()
  for application in "${APPLICATIONS[@]}"; do
    install_slot "${context}" "${application}" blue "${VERSION}" 2 &
    installations+=($!)
  done
  for installation in "${installations[@]}"; do
    wait "${installation}" || fail "The installation in ${context} failed. The reason is above."
  done
  log_info "Both applications are ready in ${context}."
done
