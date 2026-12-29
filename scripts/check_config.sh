#!/usr/bin/env bash
# Checks the shell scripts, the Helm charts, the session scripts and the GitHub workflow. It needs
# no cluster and no Google account.
source "$(dirname "${BASH_SOURCE[0]}")/apps_common.sh"

require_no_arguments "$@"
require_commands helm jq python3 uvx
# Fixed versions, so that a new release of a tool cannot suddenly fail an unchanged project.
readonly SHELLCHECK="shellcheck-py==0.12.0.1"
readonly ACTIONLINT="actionlint-py==1.7.12.25"

check_shell_scripts() {
  cd "${REPOSITORY_ROOT}/scripts"
  # SC2153 mistakes CONTEXTS, which apps_common.sh sets, for a misspelling of CONTEXT.
  uvx --quiet --from "${SHELLCHECK}" shellcheck --external-sources --exclude=SC2153 ./*.sh ../local/*.sh ../tests/session/*.sh ||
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
      --values "${VALUES_FOLDER}/${CONTEXTS[0]}/${application}.yaml" --set-string version=1.0.0)
    for slot in blue green; do
      check_chart "the ${application} chart, ${slot} slot" "${values[@]}" --set "releaseSlot=${slot}"
    done
    expect_refusal "an unknown slot for ${application}" "${values[@]}" --set releaseSlot=red
  done
  values=("${CHARTS}/traffic" --values "${VALUES_FOLDER}/${CONTEXTS[0]}/traffic.yaml")
  check_chart "the traffic chart" "${values[@]}"
  expect_refusal "traffic for a slot that is empty" "${values[@]}" \
    --set applications.quotes-api.candidateWeight=10
}

# Renders the charts with the settings that a real session would write, from sample Terraform results.
check_cloud_charts() {
  local folder context application
  folder="$(mktemp --directory)"
  # shellcheck disable=SC2064 # The folder is known now and not when the script ends.
  trap "rm --recursive --force '${folder}'" EXIT
  python3 "${REPOSITORY_ROOT}/scripts/write_cloud_settings.py" --folder "${folder}" --project test-project \
    --image-repository us-docker.pkg.dev/test-project/applications <"${REPOSITORY_ROOT}/tests/session/platform_output.json"
  for context in apps-us-east1 apps-us-central1; do
    for application in "${APPLICATIONS[@]}"; do
      check_chart "the ${application} chart in ${context}" "${CHARTS}/web-service" \
        --values "${REPOSITORY_ROOT}/deploy/values/${application}.yaml" \
        --values "${folder}/values/${context}/${application}.yaml" --set-string releaseSlot=blue,version=1.0.0 \
        --set-string "image.digest=sha256:$(printf '%064d' 1)"
    done
    check_chart "the traffic chart in ${context}" "${CHARTS}/traffic" \
      --values "${folder}/values/${context}/traffic.yaml"
  done
  check_chart "the public gateway chart" "${CHARTS}/public-gateway" \
    --set-string address=address,certificate=certificate,sslPolicy=policy
  expect_refusal "a public gateway without a certificate" "${CHARTS}/public-gateway" \
    --set-string address=address,sslPolicy=policy
}

check_session_scripts() {
  "${REPOSITORY_ROOT}/tests/session/run_session_tests.sh" >&2 || fail "The session tests failed. See above."
  log_info "PASS: the scripts that start and end a cloud session."
}

check_workflow() {
  uvx --quiet --from "${ACTIONLINT}" actionlint "${REPOSITORY_ROOT}"/.github/workflows/*.yaml ||
    fail "The GitHub workflow has problems. They are listed above."
  log_info "PASS: the GitHub workflow."
}

check_shell_scripts
check_charts
check_cloud_charts
check_session_scripts
check_workflow
