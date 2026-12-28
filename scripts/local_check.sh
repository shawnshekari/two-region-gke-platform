#!/usr/bin/env bash
# Proves that the local test cluster works: nodes, metrics, the Gateway path and Postgres.
# It stops at the first failure and returns a non-zero exit code.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

readonly TEST_PAGE_URL="http://localhost:${LOCAL_HTTP_PORT}/test-page"

remove_test_page() {
  kubectl delete --filename "${REPOSITORY_ROOT}/local/test-page.yaml" --ignore-not-found --wait >/dev/null
}

check_nodes() {
  local ready_node_count
  ready_node_count="$(kubectl get nodes --output json |
    jq '[.items[] | select(any(.status.conditions[]; .type == "Ready" and .status == "True"))] | length')"
  [[ "${ready_node_count}" -eq 2 ]] || fail "Expected 2 ready nodes and found ${ready_node_count}."
  log_info "PASS: both nodes are ready."
}

check_metrics() {
  # Autoscaling needs these numbers. They take a short while to appear on a new cluster.
  local attempt
  for attempt in $(seq 1 40); do
    if kubectl top nodes >/dev/null 2>&1; then
      log_info "PASS: CPU and memory metrics are available."
      return
    fi
    sleep 3
  done
  fail "Metrics were still missing after ${attempt} attempts."
}

check_test_page() {
  trap remove_test_page EXIT
  kubectl apply --filename "${REPOSITORY_ROOT}/local/test-page.yaml" >/dev/null
  kubectl --namespace test-page rollout status deployment/test-page --timeout=120s >/dev/null
  local attempt response=""
  for attempt in $(seq 1 20); do
    response="$(curl --silent --fail --max-time 5 "${TEST_PAGE_URL}" || true)"
    if grep --quiet "Name: schwab-test-page" <<<"${response}"; then
      log_info "PASS: the test page answers through the Gateway at ${TEST_PAGE_URL}"
      return
    fi
    sleep 2
  done
  fail "The test page did not answer after ${attempt} attempts. Last response: '${response}'"
}

check_database() {
  local answer
  answer="$(kubectl --namespace database exec statefulset/postgres -- \
    psql --username postgres --dbname events --tuples-only --no-align --command 'SELECT 1')"
  [[ "${answer}" == "1" ]] || fail "Postgres gave an unexpected answer: '${answer}'"
  log_info "PASS: Postgres answers queries."
}

require_commands kubectl jq curl
[[ -f "${KUBECONFIG}" ]] || fail "The test cluster is not running. Run: make up"
check_nodes
check_metrics
check_database
check_test_page
log_info "All local checks passed."
