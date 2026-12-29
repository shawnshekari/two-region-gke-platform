#!/usr/bin/env bash
# Checks the Terraform code: format, validity, its own tests, and a security scan. It never signs
# in to Google Cloud, so it cannot create or change anything.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

require_no_arguments "$@"
require_commands terraform uvx
readonly TERRAFORM_FOLDER="${REPOSITORY_ROOT}/terraform"

terraform fmt -check -diff -recursive "${TERRAFORM_FOLDER}" ||
  fail "Some files are not formatted. Run: terraform fmt -recursive terraform"
log_info "PASS: the format."

for stack in "${TERRAFORM_FOLDER}"/*/; do
  name="$(basename "${stack}")"
  [[ "${name}" == "modules" ]] && continue
  # A read-only lock file makes this fail if a provider is not the version that we committed.
  terraform -chdir="${stack}" init -backend=false -input=false -lockfile=readonly >/dev/null ||
    fail "${name} could not be prepared."
  terraform -chdir="${stack}" validate >/dev/null || fail "${name} is not valid."
  terraform -chdir="${stack}" test >&2 || fail "The tests of ${name} failed."
  log_info "PASS: ${name} is valid and its tests pass."
done

uvx --quiet checkov --directory "${TERRAFORM_FOLDER}" --framework terraform --quiet --compact >&2 ||
  fail "The security scan found problems. They are listed above."
log_info "PASS: the security scan."
