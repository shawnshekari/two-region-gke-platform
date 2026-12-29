#!/usr/bin/env bash
# Creates the local test cluster with a Gateway and one shared Postgres database.
# It is safe to run again: an existing cluster is kept and its settings are re-applied.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

require_local_target
require_no_arguments "$@"

check_this_machine() {
  require_commands podman k3d kubectl jq openssl ss
  require_podman_socket

  local controllers_file
  controllers_file="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers"
  [[ -r "${controllers_file}" ]] || fail "Cannot read ${controllers_file}. cgroup v2 is required."
  grep --quiet --word-regexp cpuset "${controllers_file}" ||
    fail "The cpuset controller is not delegated. See docs/local-environment.md."
}

check_port_is_free() {
  if [[ -n "$(ss --no-header --listening --tcp --numeric "sport = :${LOCAL_HTTP_PORT}")" ]]; then
    fail "Port ${LOCAL_HTTP_PORT} is already in use by another program."
  fi
}

create_cluster() {
  if cluster_exists; then
    log_info "Cluster ${CLUSTER_NAME} already exists, so it is kept."
    k3d cluster start "${CLUSTER_NAME}"
  else
    check_port_is_free
    log_info "Creating cluster ${CLUSTER_NAME}."
    k3d cluster create --config "${REPOSITORY_ROOT}/local/k3d-cluster.yaml"
  fi
  # umask keeps the file private, because it holds administrator credentials.
  (umask 077 && k3d kubeconfig get "${CLUSTER_NAME}" >"${KUBECONFIG}")
  kubectl wait --for=condition=Ready nodes --all --timeout=120s
}

wait_for_gateway_support() {
  log_info "Waiting for Traefik and the Gateway API."
  local attempt
  for attempt in $(seq 1 60); do
    if kubectl get gatewayclass traefik >/dev/null 2>&1; then
      kubectl wait --for=condition=Accepted gatewayclass/traefik --timeout=60s
      kubectl --namespace kube-system rollout status deployment/traefik --timeout=120s
      return
    fi
    sleep 3
  done
  fail "Traefik did not offer the Gateway API after ${attempt} attempts."
}

# Secret Manager holds these in GCP. Here they are random, and exist only in this cluster.
# They are passed as files in a private folder, so that they never appear in a process list.
create_secrets() {
  local folder name
  folder="$(mktemp --directory)"
  for name in password migration-password database-password api-key; do
    openssl rand -hex 24 | tr -d '\n' >"${folder}/${name}"
  done
  kubectl --namespace apps create secret generic events-api \
    --from-file="${folder}/database-password" --from-file="${folder}/api-key"
  kubectl --namespace apps create secret generic events-api-migrations \
    --from-file="${folder}/migration-password"
  # This one is last, because its presence means that all of them exist.
  kubectl --namespace database create secret generic postgres-admin \
    --from-file="${folder}/password" --from-file="${folder}/migration-password"
  rm --recursive --force "${folder}"
}

# Creates the CI/CD user and the key that marks test transactions, which only that user may
# read. The applications receive only the fingerprint of the key.
create_test_key() {
  kubectl apply --filename "${REPOSITORY_ROOT}/local/ci-cd-user.yaml"
  kubectl create namespace apps --dry-run=client --output yaml | kubectl apply --filename -
  if ! kubectl --namespace ci-cd get secret test-transactions >/dev/null 2>&1; then
    openssl rand -hex 24 | tr -d '\n' |
      kubectl --namespace ci-cd create secret generic test-transactions --from-file=test-key=/dev/stdin
  fi
  local fingerprint
  fingerprint="$(kubectl --namespace ci-cd get secret test-transactions --output jsonpath='{.data.test-key}' |
    base64 --decode | sha256sum | cut --delimiter=' ' --fields=1)"
  kubectl --namespace apps create configmap test-transactions \
    --from-literal=TEST_KEY_SHA256="${fingerprint}" --dry-run=client --output yaml |
    kubectl apply --filename -
}

# Starts Postgres without waiting, so that it starts up while Traefik does the same.
start_database() {
  log_info "Creating the shared Postgres database."
  local namespace
  for namespace in database apps; do
    kubectl create namespace "${namespace}" --dry-run=client --output yaml | kubectl apply --filename -
  done
  # Keep existing passwords, because the stored data was created with them.
  if ! kubectl --namespace database get secret postgres-admin >/dev/null 2>&1; then
    create_secrets
  fi
  kubectl --namespace database create configmap postgres-setup \
    --from-file=create-accounts.sh="${REPOSITORY_ROOT}/local/postgres-init.sh" \
    --dry-run=client --output yaml | kubectl apply --filename -
  kubectl apply --filename "${REPOSITORY_ROOT}/local/postgres.yaml"
}

wait_for_database() {
  log_info "Waiting for Postgres."
  kubectl --namespace database rollout status statefulset/postgres --timeout=180s
}

create_gateway() {
  log_info "Creating the local Gateway."
  kubectl apply --filename "${REPOSITORY_ROOT}/local/gateway.yaml"
  kubectl --namespace gateway wait --for=condition=Programmed gateway/local-gateway --timeout=60s
}

check_this_machine
create_cluster
create_test_key
start_database
wait_for_gateway_support
create_gateway
wait_for_database
log_info "The test cluster is ready at http://localhost:${LOCAL_HTTP_PORT}"
