#!/usr/bin/env bash
# Deletes the local test cluster and everything stored in it. Running it twice is harmless.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

require_local_target
require_no_arguments "$@"
require_commands k3d jq
require_podman_socket

if cluster_exists; then
  log_info "Deleting cluster ${CLUSTER_NAME}."
  k3d cluster delete "${CLUSTER_NAME}"
else
  log_info "Cluster ${CLUSTER_NAME} does not exist, so there is nothing to delete."
fi
rm --force "${KUBECONFIG}"
