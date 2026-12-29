#!/usr/bin/env bash
# Creates the platform in Google Cloud and installs both applications. This costs money, from $0.66
# to $1.00 an hour, until scripts/session_stop.sh deletes it again.
# Usage: scripts/session_start.sh VERSION [TERRAFORM ARGUMENTS]
# Example for the recovery tests: scripts/session_start.sh 1.0.1 -var database_standby=true
source "$(dirname "${BASH_SOURCE[0]}")/cloud_common.sh"

[[ $# -ge 1 ]] || fail "Usage: $0 VERSION [TERRAFORM ARGUMENTS]"
readonly VERSION="$1"
shift
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "The version must look like 1.2.3, not '${VERSION}'."
readonly SCRIPTS="${REPOSITORY_ROOT}/scripts"
readonly PLAN="${SESSION_FOLDER}/platform.tfplan"

check_readiness() {
  require_commands curl gcloud gke-gcloud-auth-plugin helm jq kubectl loginctl podman python3 systemctl terraform
  [[ -t 0 || -n "${APPROVED_PROJECT:-}" ]] ||
    fail "A person has to approve the cost. Run this in a terminal, or name the project in APPROVED_PROJECT."
  [[ -f "${PLATFORM}/terraform.tfvars" ]] ||
    fail "Copy terraform.tfvars.example to terraform.tfvars in terraform/platform and fill it in."
  load_foundation
  "${SCRIPTS}/check_leftovers.sh" || fail "Clean up the last session first: scripts/session_stop.sh"
  "${SCRIPTS}/publish_images.sh" "${VERSION}"
}

# Shows what will be created, and continues only if a person types the name of the project.
approve_plan() {
  mkdir --parents "${SESSION_FOLDER}"
  chmod 700 "${SESSION_FOLDER}"
  sign_in
  platform_terraform init -input=false >/dev/null
  platform_terraform plan -input=false -out="${PLAN}" "$@" >"${SESSION_FOLDER}/plan.log" ||
    fail "The plan failed. See ${SESSION_FOLDER}/plan.log"
  grep '^Plan:' < <(platform_terraform show -no-color "${PLAN}") >&2
  log_warning "This costs from \$0.66 to \$1.00 an hour. It is deleted automatically after ${SESSION_HOURS} hours."
  local answer="${APPROVED_PROJECT:-}"
  [[ -n "${answer}" ]] || read -r -p "Type ${PROJECT_ID} to create it: " answer
  [[ "${answer}" == "${PROJECT_ID}" ]] || fail "Not approved, so nothing was created."
}

create_platform() {
  # The timer comes first, so that nothing can exist without a planned end.
  arm_teardown
  log_info "Creating the platform. This takes about 20 minutes."
  sign_in
  platform_terraform apply -input=false "${PLAN}" >"${SESSION_FOLDER}/apply.log" 2>&1 ||
    fail "The platform is incomplete. See ${SESSION_FOLDER}/apply.log, then run scripts/session_stop.sh"
  rm "${PLAN}"
  platform_terraform output -json |
    python3 "${SCRIPTS}/write_cloud_settings.py" --folder "${SESSION_FOLDER}" \
      --project "${PROJECT_ID}" --image-repository "${IMAGE_REPOSITORY}"
}

# Gives kubectl access to a cluster, under the short name that the other scripts use.
connect_to_cluster() {
  local name="$1" location="$2"
  gcloud container clusters get-credentials "${name}" --location "${location}" --project "${PROJECT_ID}"
  kubectl config rename-context "gke_${PROJECT_ID}_${location}_${name}" "${name}" >/dev/null
}

# Creates what the charts expect to find. The applications only get the fingerprint of the key
# that marks test transactions.
prepare_cluster() {
  local context="$1" fingerprint="$2" namespace
  for namespace in apps gateway; do
    kubectl --context "${context}" create namespace "${namespace}" --dry-run=client --output yaml |
      kubectl --context "${context}" apply --filename - >/dev/null
  done
  kubectl --context "${context}" --namespace apps create configmap test-transactions \
    --from-literal=TEST_KEY_SHA256="${fingerprint}" --dry-run=client --output yaml |
    kubectl --context "${context}" apply --filename - >/dev/null
  kubectl --context "${context}" apply --filename "${REPOSITORY_ROOT}/deploy/google-cloud/network-logging.yaml" >/dev/null
  log_info "${context} is prepared."
}

prepare_clusters() {
  local fingerprint name location role gateway
  fingerprint="$(gcloud secrets versions access latest --secret test-transaction-key --project "${PROJECT_ID}" |
    sha256sum | cut --delimiter=' ' --fields=1)"
  while read -r name location role; do
    connect_to_cluster "${name}" "${location}"
    prepare_cluster "${name}" "${fingerprint}"
    [[ "${role}" == "primary" ]] || continue
    gateway="$(platform_terraform output -json gateway)"
    helm --kube-context "${name}" --namespace gateway upgrade --install public-gateway \
      "${REPOSITORY_ROOT}/deploy/charts/public-gateway" \
      --set-string "address=$(jq --raw-output .address <<<"${gateway}")" \
      --set-string "certificate=$(jq --raw-output .certificate <<<"${gateway}")" \
      --set-string "sslPolicy=$(jq --raw-output .ssl_policy <<<"${gateway}")" >/dev/null
    log_info "The public gateway is requested in ${name}."
  done < <(platform_terraform output -json clusters | jq --raw-output '.[] | "\(.name) \(.location) \(.role)"')
}

# Google adds the shared services to a cluster only after its first node runs, a few minutes after
# Terraform is done. Without them, the applications cannot be installed.
wait_until_clusters_are_ready() {
  local context deadline=$((SECONDS + 900))
  for context in $(kubectl config get-contexts --output name); do
    log_info "Waiting until ${context} has a node and the shared services."
    until kubectl --context "${context}" get crd serviceexports.net.gke.io serviceimports.net.gke.io >/dev/null 2>&1 &&
      kubectl --context "${context}" wait --for=condition=Ready nodes --all --timeout=60s >/dev/null 2>&1; do
      ((SECONDS < deadline)) || fail "${context} was not ready after 15 minutes. Look at its nodes and at the fleet features."
      sleep 5
    done
  done
}

# Continues as soon as both applications answer through the public address. A new load balancer does
# not start everywhere at once, so one good answer is not enough: five rounds in a row must be good.
wait_for_public_address() {
  local url certificate=() answers="" good_rounds=0 deadline=$((SECONDS + 1800)) path
  url="$(platform_terraform output -raw public_url)"
  [[ ! -f "${SESSION_FOLDER}/certificate.pem" ]] || certificate=(--cacert "${SESSION_FOLDER}/certificate.pem")
  log_info "Waiting for ${url}. A new global load balancer needs up to 15 minutes."
  while ((good_rounds < 5)); do
    ((SECONDS < deadline)) || fail "${url} was not ready after 30 minutes. The last answers were: ${answers}"
    answers=""
    for path in /quote/SCHW /events; do
      # Failed requests count against the error budget, so no more are sent than needed.
      [[ "${path}" == "/quote/SCHW" || "${answers}" == "200 " ]] || break
      answers+="$(curl --silent --max-time 5 --output /dev/null --write-out '%{http_code} ' \
        ${certificate[@]+"${certificate[@]}"} "${url}${path}" || true)"
    done
    # events-api refuses a request without a key (401), which proves that the request reached it.
    if [[ "${answers}" == "200 401 " ]]; then
      good_rounds=$((good_rounds + 1))
      sleep 1
    else
      good_rounds=0
      sleep 15
    fi
  done
}

check_readiness
approve_plan "$@"
create_platform
prepare_clusters
wait_until_clusters_are_ready
"${SCRIPTS}/deploy_apps.sh" "${VERSION}"
wait_for_public_address
"${SCRIPTS}/check_regression.sh"
log_info "The session is running. Use the release scripts with TARGET=cloud in front of them."
log_info "When you are done, run: scripts/session_stop.sh"
