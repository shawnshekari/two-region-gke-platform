#!/usr/bin/env bash
# Builds both images, uploads them as the CI/CD user, and signs them. The clusters in Google Cloud
# refuse every image that is not signed. It is safe to run again: a published version is kept.
# Usage: scripts/publish_images.sh 1.2.3
source "$(dirname "${BASH_SOURCE[0]}")/cloud_common.sh"

[[ $# -eq 1 ]] || fail "Usage: $0 VERSION"
readonly VERSION="$1"
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "The version must look like 1.2.3, not '${VERSION}'."
require_commands gcloud podman terraform
load_foundation
SIGNING_KEY="$(foundation_output image_signing_key_version)"
# Terraform gives the full address of the key, and the signing command only accepts the part after it.
SIGNING_KEY="${SIGNING_KEY#//cloudkms.googleapis.com/v1/}"
readonly SIGNING_KEY
readonly CI_CD_ACCOUNT="role-ci-cd@${PROJECT_ID}.iam.gserviceaccount.com"

LOGIN_FOLDER="$(mktemp --directory)"
readonly LOGIN_FOLDER
trap 'rm --recursive --force "${LOGIN_FOLDER}"' EXIT
gcloud auth print-access-token --impersonate-service-account "${CI_CD_ACCOUNT}" 2>/dev/null |
  podman login --authfile "${LOGIN_FOLDER}/login.json" --username oauth2accesstoken --password-stdin \
    "https://${IMAGE_REPOSITORY%%/*}" >/dev/null || fail "The CI/CD user could not sign in to upload images."

# Prints the digest of a published version, or nothing if there is none.
published_digest() {
  cloud_list artifacts docker tags list "${IMAGE_REPOSITORY}/$1" --filter="tag~/tags/${VERSION//./\\.}$" \
    --format='value(version.basename())' 2>/dev/null
}

publish() {
  local application="$1" image="${IMAGE_REPOSITORY}/$1" digest signatures answer
  digest="$(published_digest "${application}")" || fail "The published versions of ${application} could not be read."
  if [[ -n "${digest}" ]]; then
    log_info "${application} ${VERSION} is already published, so it is kept."
  else
    log_info "Building and uploading ${application} ${VERSION}."
    podman build --quiet --target "${application}" --tag "${image}:${VERSION}" "${REPOSITORY_ROOT}/apps" >/dev/null
    podman push --quiet --authfile "${LOGIN_FOLDER}/login.json" "${image}:${VERSION}"
    digest="$(published_digest "${application}")"
    [[ -n "${digest}" ]] || fail "${application} was uploaded but cannot be found."
  fi

  signatures="$(cloud_list container binauthz attestations list --attestor "${TF_VAR_attestor}" \
    --artifact-url "${image}@${digest}" --format='value(name)')" || fail "The signatures could not be read."
  if [[ -z "${signatures}" ]]; then
    # Google offers this command only as a beta version.
    answer="$(cloud_list beta container binauthz attestations sign-and-create \
      --artifact-url "${image}@${digest}" --attestor "${TF_VAR_attestor}" --keyversion "${SIGNING_KEY}" \
      --impersonate-service-account "${CI_CD_ACCOUNT}" 2>&1)" ||
      fail "${application} could not be signed. Google answered: ${answer}"
  fi
  log_info "PASS: ${application} ${VERSION} is published and signed: ${digest}"
}

for application in quotes-api events-api; do
  publish "${application}"
done
