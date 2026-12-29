#!/usr/bin/env bash
# Looks up every library that the applications use in a public list of known vulnerabilities.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

require_no_arguments "$@"
require_commands uv uvx
requirements="$(mktemp)"
trap 'rm --force "${requirements}"' EXIT
cd "${REPOSITORY_ROOT}/apps"
uv export --quiet --frozen --no-dev --all-packages --no-emit-workspace \
  --format requirements-txt >"${requirements}"
[[ -s "${requirements}" ]] || fail "The list of libraries is empty, so nothing would be checked."
uvx --quiet pip-audit --disable-pip --require-hashes --requirement "${requirements}" ||
  fail "A library has a known vulnerability, or the list could not be reached."
log_info "PASS: no library has a known vulnerability."
