#!/usr/bin/env bash
# Builds the container images of both services and loads them into the local test cluster.
# Usage: scripts/build_images.sh 1.2.3
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_local_target
[[ $# -eq 1 ]] || fail "Usage: $0 VERSION"
readonly VERSION="$1"
require_valid_version "${VERSION}"
require_commands podman kubectl k3d jq
cluster_exists || fail "The test cluster is not running. Run: make up"

images=()
for application in "${APPLICATIONS[@]}"; do
  log_info "Building ${application} ${VERSION}."
  podman build --quiet --target "${application}" --tag "localhost/${application}:${VERSION}" \
    "${REPOSITORY_ROOT}/apps" >/dev/null
  images+=("localhost/${application}:${VERSION}")
done

log_info "Loading the images into both nodes of the test cluster."
archive="$(mktemp)"
trap 'rm --force "${archive}"' EXIT
podman save --quiet --multi-image-archive --output "${archive}" "${images[@]}"
imports=()
for node in $(kubectl get nodes --output name); do
  podman exec --interactive "${node#node/}" ctr --namespace k8s.io images import - <"${archive}" >/dev/null &
  imports+=($!)
done
for import in "${imports[@]}"; do
  wait "${import}" || fail "An image could not be loaded into the test cluster."
done
log_info "The images are ready."
