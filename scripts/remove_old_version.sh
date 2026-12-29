#!/usr/bin/env bash
# Removes the version that no longer serves customers. After this, a rollback means releasing
# the old version again, so wait about 30 minutes after a release.
# Usage: scripts/remove_old_version.sh APPLICATION
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

[[ $# -eq 1 ]] || fail "Usage: $0 APPLICATION"
readonly APPLICATION="$1"
require_valid_application "${APPLICATION}"
require_commands kubectl helm jq

OLD_SLOT="$(other_slot "$(traffic_setting "${APPLICATION}" live)")"
[[ "$(traffic_setting "${APPLICATION}" candidateWeight)" == "0" ]] ||
  fail "The ${OLD_SLOT} slot still receives traffic, so it was not removed."
change_traffic_everywhere "${APPLICATION}" "candidate="
sleep "${SETTLE_SECONDS:-3}"
for context in "${CONTEXTS[@]}"; do
  helm_in "${context}" uninstall "${APPLICATION}-${OLD_SLOT}" --ignore-not-found --wait >/dev/null
done
log_info "The ${OLD_SLOT} slot of ${APPLICATION} is empty."
