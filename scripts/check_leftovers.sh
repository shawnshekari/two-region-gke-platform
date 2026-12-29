#!/usr/bin/env bash
# Proves that a session left nothing behind that costs money or blocks the next session. It only
# reads. A question that Google does not answer counts as a failure, and never as "nothing found".
source "$(dirname "${BASH_SOURCE[0]}")/cloud_common.sh"

require_no_arguments "$@"
require_commands gcloud terraform
load_foundation

# Each line: a description, and the gcloud list command that finds it. Nothing in the foundation
# stack shows up in these lists. Google's own "default" network is free and is left alone.
readonly SEARCHES=(
  "GKE clusters|container clusters list --format=value(name)"
  "fleet members|container fleet memberships list --format=value(name)"
  "machines|compute instances list --format=value(name)"
  "machine groups|compute instance-groups list --format=value(name)"
  "disks|compute disks list --format=value(name)"
  "snapshots|compute snapshots list --format=value(name)"
  "addresses|compute addresses list --format=value(name)"
  "load balancer entrances|compute forwarding-rules list --format=value(name)"
  "load balancer proxies|compute target-https-proxies list --format=value(name)"
  "load balancer routes|compute url-maps list --format=value(name)"
  "load balancer services|compute backend-services list --format=value(name)"
  "endpoint groups|compute network-endpoint-groups list --format=value(name)"
  "health checks|compute health-checks list --format=value(name)"
  "certificates|compute ssl-certificates list --format=value(name)"
  "Cloud Armor policies|compute security-policies list --format=value(name)"
  "internet gateways|compute routers list --format=value(name)"
  "databases|sql instances list --format=value(name)"
  "database backups|sql backups list --instance=- --format=value(id)"
  "networks|compute networks list --filter=name!=default --format=value(name)"
  "secrets|secrets list --format=value(name)"
  "DNS zones|dns managed-zones list --format=value(name)"
  "uptime checks|monitoring uptime list-configs --format=value(displayName)"
)

RESULTS="$(mktemp --directory)"
readonly RESULTS
trap 'rm --recursive --force "${RESULTS}"' EXIT

# Asks one question and keeps the answer in a file, because all questions run at the same time.
search() {
  local number="$1" description="${2%%|*}" arguments
  read -r -a arguments <<<"${2#*|}"
  if ! cloud_list "${arguments[@]}" >"${RESULTS}/${number}.found" 2>"${RESULTS}/${number}.problem"; then
    echo "${description}: $(head --lines=3 "${RESULTS}/${number}.problem" | tr '\n' ' ')" >"${RESULTS}/${number}.failed"
  elif [[ -s "${RESULTS}/${number}.found" ]]; then
    echo "${description}: $(paste --serial --delimiters=' ' "${RESULTS}/${number}.found")" >"${RESULTS}/${number}.leftover"
  fi
}

for number in "${!SEARCHES[@]}"; do
  search "${number}" "${SEARCHES[number]}" &
  # Eight at a time, so that neither this computer nor Google is flooded with requests.
  (((number + 1) % 8 != 0)) || wait
done
wait

shopt -s nullglob
failures=("${RESULTS}"/*.failed) leftovers=("${RESULTS}"/*.leftover)
for file in ${failures[@]+"${failures[@]}"}; do log_error "Could not check $(<"${file}")"; done
for file in ${leftovers[@]+"${leftovers[@]}"}; do log_warning "Found $(<"${file}")"; done
[[ "${#failures[@]}" -eq 0 ]] || fail "${#failures[@]} checks failed, so it is unknown whether anything is left."
[[ "${#leftovers[@]}" -eq 0 ]] || fail "Something is left in ${PROJECT_ID}. See the list above."
log_info "PASS: ${#SEARCHES[@]} searches found nothing left in ${PROJECT_ID}."
