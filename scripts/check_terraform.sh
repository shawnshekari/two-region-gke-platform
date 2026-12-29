#!/usr/bin/env bash
# Checks the Terraform code: format, validity, a linter, its own tests, and a security scan. It
# never signs in to Google Cloud, so it cannot create or change anything.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

require_no_arguments "$@"
require_commands terraform podman uvx
readonly TERRAFORM_FOLDER="${REPOSITORY_ROOT}/terraform"
# Version 0.66.0, named by its content, so that nobody can replace it.
readonly TFLINT="ghcr.io/terraform-linters/tflint@sha256:65b9944a9274c4989492c1d79998c2801664bf8a55fddb4bd3a9e6d73a006ddc"

terraform fmt -check -diff -recursive "${TERRAFORM_FOLDER}" ||
  fail "Some files are not formatted. Run: terraform fmt -recursive terraform"
log_info "PASS: the format."

CODE_ONLY="$(mktemp --directory)"
readonly CODE_ONLY
trap 'rm --recursive --force "${CODE_ONLY}"' EXIT

# The linter and the tests get a copy without the private settings. Otherwise the tests would check
# one person's settings and not the defaults, and give a different result on every computer.
copy_code() {
  cd "${TERRAFORM_FOLDER}"
  find . \( -name '*.tf' -o -name '*.tftest.hcl' -o -name '.terraform.lock.hcl' \) -not -path '*/.terraform/*' -exec cp --parents {} "${CODE_ONLY}" \;
  chmod --recursive a+rX "${CODE_ONLY}"
}

copy_code
for stack in "${TERRAFORM_FOLDER}"/*/; do
  name="$(basename "${stack}")"
  [[ "${name}" == "modules" ]] && continue
  # A read-only lock file makes this fail if a provider is not the version that we committed.
  terraform -chdir="${stack}" init -backend=false -input=false -lockfile=readonly >/dev/null ||
    fail "${name} could not be prepared."
  terraform -chdir="${stack}" validate >/dev/null || fail "${name} is not valid."
  podman run --rm --network none --volume "${CODE_ONLY}:/data:ro" "${TFLINT}" --chdir "/data/${name}" >&2 ||
    fail "The linter found problems in ${name}. They are listed above."
  # The tests use the providers that were just prepared, instead of downloading them again.
  ln --symbolic "${stack}.terraform" "${CODE_ONLY}/${name}/.terraform"
  terraform -chdir="${CODE_ONLY}/${name}" test >&2 || fail "The tests of ${name} failed."
  log_info "PASS: ${name} is valid, the linter is content, and its tests pass."
done

uvx --quiet checkov --directory "${TERRAFORM_FOLDER}" --framework terraform --quiet --compact >&2 ||
  fail "The security scan found problems. They are listed above."
log_info "PASS: the security scan."
