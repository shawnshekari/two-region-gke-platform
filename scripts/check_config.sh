#!/usr/bin/env bash
# Checks the shell scripts, the Helm charts and the GitHub workflow. It needs no cluster.
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_no_arguments "$@"
require_commands helm uvx
# Fixed versions, so that a new release of a tool cannot suddenly fail an unchanged project.
readonly SHELLCHECK="shellcheck-py==0.12.0.1"
readonly ACTIONLINT="actionlint-py==1.7.12.25"

check_shell_scripts() {
  cd "${REPOSITORY_ROOT}/scripts"
  # SC2153 mistakes CONTEXTS, which apps_common.sh sets, for a misspelling of CONTEXT.
  uvx --quiet --from "${SHELLCHECK}" shellcheck --external-sources --exclude=SC2153 ./*.sh ../local/*.sh ||
    fail "The shell scripts have problems. They are listed above."
  log_info "PASS: the shell scripts."
}

# Renders a chart, because some mistakes only show up in the finished files.
check_chart() {
  local description="$1"
  shift
  helm lint --quiet --strict "$@" >&2 || fail "${description} has problems. They are listed above."
  helm template check "$@" >/dev/null || fail "${description} could not be rendered."
  log_info "PASS: ${description}."
}

# Proves that a chart refuses a wrong value, instead of installing something broken.
expect_refusal() {
  local description="$1"
  shift
  if helm template check "$@" >/dev/null 2>&1; then
    fail "The chart accepted ${description}."
  fi
  log_info "PASS: the chart refuses ${description}."
}

check_charts() {
  local application slot values
  for application in "${APPLICATIONS[@]}"; do
    values=("${CHARTS}/web-service"
      --values "${REPOSITORY_ROOT}/deploy/values/${application}.yaml"
      --values "${VALUES_FOLDER}/${application}.yaml" --set-string version=1.0.0)
    for slot in blue green; do
      check_chart "the ${application} chart, ${slot} slot" "${values[@]}" --set "releaseSlot=${slot}"
    done
    expect_refusal "an unknown slot for ${application}" "${values[@]}" --set releaseSlot=red
  done
  values=("${CHARTS}/traffic" --values "${VALUES_FOLDER}/traffic.yaml")
  check_chart "the traffic chart" "${values[@]}"
  expect_refusal "traffic for a slot that is empty" "${values[@]}" \
    --set applications.quotes-api.candidateWeight=10
}

check_workflow() {
  uvx --quiet --from "${ACTIONLINT}" actionlint "${REPOSITORY_ROOT}"/.github/workflows/*.yaml ||
    fail "The GitHub workflow has problems. They are listed above."
  log_info "PASS: the GitHub workflow."
}

check_shell_scripts
check_charts
check_workflow
