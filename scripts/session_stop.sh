#!/usr/bin/env bash
# Deletes the platform and proves that nothing billable is left. The foundation stays. A timer runs
# this script at the end of a session, so it never asks a question. It is safe to run again.
#
# The order matters. Google creates the load balancer because of what is in Kubernetes, so
# Terraform does not know about it. If the clusters were deleted first, it would stay and cost money.
source "$(dirname "${BASH_SOURCE[0]}")/cloud_common.sh"

require_no_arguments "$@"
require_commands gcloud helm jq kubectl terraform
load_foundation
sign_in

# Asks Kubernetes to remove everything in one namespace. A cluster that does not answer must not
# stop the teardown, because the later steps clean up after it.
remove_from_kubernetes() {
  local namespace="$1" context release
  if [[ ! -f "${KUBECONFIG}" ]]; then
    log_warning "There is no access to any cluster, so the load balancer is deleted directly."
    return
  fi
  for context in $(kubectl config get-contexts --output name); do
    if ! kubectl --context "${context}" get namespaces --request-timeout=20s >/dev/null 2>&1; then
      log_warning "${context} does not answer. What it created is deleted directly."
      continue
    fi
    for release in $(helm --kube-context "${context}" --namespace "${namespace}" list --short); do
      log_info "Removing ${release} from ${context}."
      helm --kube-context "${context}" --namespace "${namespace}" uninstall "${release}" --timeout 120s >/dev/null ||
        log_warning "${release} could not be removed from ${context}."
    done
  done
}

# How Google names what it creates for a gateway or a service that several clusters share.
# The inner quotation marks are needed, because gcloud crashes on brackets without them.
readonly PUBLIC_ENTRANCE='name~"^gkemcg1-"'
readonly CREATED_BY_GATEWAY='name~"^(gkemcg1|gkemcs)-"'

# The public entrance closes while the applications still run. Otherwise the last requests would
# fail and count against the error budget, although nothing was wrong. Closing it is not essential,
# so after five minutes the teardown continues anyway.
wait_until_entrance_is_closed() {
  local attempt remaining
  for attempt in $(seq 1 30); do
    remaining="$(cloud_list compute forwarding-rules list --filter="${PUBLIC_ENTRANCE}" --format='value(name)' |
      wc --lines)" || remaining="unknown"
    [[ "${remaining}" != "0" ]] || return 0
    sleep 10
  done
  log_warning "The public entrance is still open after ${attempt} attempts. The teardown continues."
}

wait_until_load_balancer_is_gone() {
  local attempt remaining="unknown"
  for attempt in $(seq 1 40); do
    # A question that Google does not answer must not count as "nothing is left".
    remaining="$({
      cloud_list compute forwarding-rules list --filter="${CREATED_BY_GATEWAY}" --format='value(name)' &&
        cloud_list compute backend-services list --filter="${CREATED_BY_GATEWAY}" --format='value(name)'
    } | wc --lines)" || remaining="unknown"
    [[ "${remaining}" != "0" ]] || return 0
    sleep 15
  done
  log_warning "After ${attempt} attempts, parts of the load balancer remain: ${remaining}. They are deleted directly."
}

# Deletes one kind of thing that Google's controllers created and did not clean up. The names must
# match, so that nothing else in the project can be touched.
delete_strays() {
  local kind="$1" filter="$2" name place found
  if ! found="$(cloud_list compute "${kind}" list --filter="${filter}" --format='value(name,zone.basename())')"; then
    log_warning "Google did not answer which ${kind} are left. The leftover check at the end looks again."
    return 0
  fi
  # The last part of each line is the zone, or "global" for things that belong to no zone.
  while read -r name place; do
    [[ -n "${name}" ]] || continue
    log_info "Deleting a leftover: ${kind} ${name}"
    local where=(--global)
    [[ -z "${place}" ]] || where=(--zone "${place}")
    [[ "${kind}" != "firewall-rules" ]] || where=()
    gcloud compute "${kind}" delete "${name}" ${where[@]+"${where[@]}"} --project "${PROJECT_ID}" --quiet 2>/dev/null ||
      log_warning "${kind} ${name} could not be deleted yet."
  done <<<"${found}"
}

delete_stray_load_balancer() {
  local kind
  # Each kind is used by the one before it, so this order is the only one that works.
  for kind in forwarding-rules target-https-proxies url-maps backend-services health-checks; do
    delete_strays "${kind}" "${CREATED_BY_GATEWAY}"
  done
  delete_strays network-endpoint-groups 'network~"/platform$"'
}

# Switches off the two features that connect the clusters. Google refuses this while a gateway still
# uses them, and a gateway stays for ever if Google's controller has stopped answering. Forcing it is
# safe here, because the load balancer was deleted just before and the clusters are deleted next.
switch_off_fleet_features() {
  local feature
  for feature in ingress multi-cluster-services; do
    log_info "Switching off the fleet feature ${feature}."
    gcloud container fleet "${feature}" disable --force --project "${PROJECT_ID}" --quiet >/dev/null ||
      log_warning "${feature} could not be switched off. It may be off already."
  done
}

# Deletes what Terraform created. Google's controllers can leave firewall rules and endpoint groups
# in the network, which then cannot be deleted. They are removed between the attempts.
destroy_platform() {
  local attempt
  platform_terraform init -input=false >/dev/null
  for attempt in 1 2 3; do
    sign_in
    log_info "Deleting the platform, attempt ${attempt} of 3. This takes about 15 minutes."
    if platform_terraform destroy -input=false -auto-approve "$@" >"${SESSION_FOLDER}/destroy-${attempt}.log" 2>&1; then
      return 0
    fi
    log_warning "Something could not be deleted. See ${SESSION_FOLDER}/destroy-${attempt}.log"
    delete_stray_load_balancer
    switch_off_fleet_features
    delete_strays firewall-rules 'network~"/platform$" AND name~"^(gke|k8s|mcs)"'
    sleep 30
  done
  fail "The platform still exists and costs money. Delete it by hand in the Google Cloud console."
}

mkdir --parents "${SESSION_FOLDER}"
remove_from_kubernetes gateway
wait_until_entrance_is_closed
remove_from_kubernetes apps
wait_until_load_balancer_is_gone
delete_stray_load_balancer
# The variables file is not needed to delete things, but Terraform insists on every value.
if [[ -f "${PLATFORM}/terraform.tfvars" ]]; then
  destroy_platform
else
  destroy_platform -var 'admin_networks={nobody="203.0.113.1/32"}'
fi
"${REPOSITORY_ROOT}/scripts/check_leftovers.sh" || fail "The teardown is not complete, so the timer stays."
disarm_teardown
rm --recursive --force "${SESSION_FOLDER}/values" "${SESSION_FOLDER}/settings.sh" \
  "${SESSION_FOLDER}/certificate.pem" "${KUBECONFIG}"
log_info "The session is over, and nothing billable is left. Enter its cost in docs/PLAN.md."
