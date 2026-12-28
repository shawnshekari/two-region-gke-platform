#!/usr/bin/env bash
# Creates the local test cluster with a Gateway and one shared Postgres database.
# It is safe to run again: an existing cluster is kept and its settings are re-applied.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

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

# Starts Postgres without waiting, so that it starts up while Traefik does the same.
start_database() {
  log_info "Creating the shared Postgres database."
  kubectl create namespace database --dry-run=client --output yaml | kubectl apply --filename -
  # Keep an existing password, because the stored data was created with it.
  if ! kubectl --namespace database get secret postgres-admin >/dev/null 2>&1; then
    openssl rand -hex 24 | tr -d '\n' |
      kubectl --namespace database create secret generic postgres-admin --from-file=password=/dev/stdin
  fi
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
start_database
wait_for_gateway_support
create_gateway
wait_for_database
log_info "The test cluster is ready at http://localhost:${LOCAL_HTTP_PORT}"
