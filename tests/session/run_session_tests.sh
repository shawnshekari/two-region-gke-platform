#!/usr/bin/env bash
# Tests the scripts that start and end a Google Cloud session, without Google Cloud. Every outside
# program is replaced by a stand-in that writes down how it was called. The tests prove the order
# of the steps and what happens when one fails, because mistakes here cost money.
set -euo pipefail

REPOSITORY_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp --directory)"
trap 'rm --recursive --force "${WORK}"' EXIT
export CALLS="${WORK}/calls" SITUATION="${WORK}/situation" HOME="${WORK}/home"
readonly COPY="${WORK}/repository"
mkdir --parents "${WORK}/bin" "${SITUATION}" "${HOME}" "${COPY}/terraform/"{foundation,platform}
cp --recursive "${REPOSITORY_ROOT}/scripts" "${REPOSITORY_ROOT}/deploy" "${REPOSITORY_ROOT}/tests" "${COPY}/"
touch "${COPY}/terraform/foundation/terraform.tfstate" "${COPY}/terraform/platform/terraform.tfvars"

# One stand-in plays every program. Files in SITUATION tell it what should go wrong.
cat >"${WORK}/bin/stand-in" <<'STANDIN'
#!/usr/bin/env bash
name="$(basename "$0")"
echo "${name} $*" >>"${CALLS}"
# The real gcloud crashes on a search pattern with brackets that is not in quotation marks.
if [[ "${name}" == "gcloud" && "$*" =~ ~[^\"\ ]*\( ]]; then
  echo "unreadable filter: $*" >>"${CALLS}"
  exit 1
fi
case "${name} $*" in
  "loginctl show-user"*) echo yes ;;
  "terraform -chdir="*"/foundation output -raw image_repository") echo us-docker.pkg.dev/test-project/applications ;;
  "terraform -chdir="*"/foundation output -raw "*) echo "projects/test-project/thing/1" ;;
  *" output -json clusters") jq .clusters.value "${PLATFORM_OUTPUT}" ;;
  *" output -json gateway") jq .gateway.value "${PLATFORM_OUTPUT}" ;;
  *" output -json") cat "${PLATFORM_OUTPUT}" ;;
  *" output -raw public_url") echo https://203.0.113.10 ;;
  *" show -no-color "*) echo "Plan: 59 to add, 0 to change, 0 to destroy." ;;
  *" plan "*) touch "${PLAN_FILE}" ;;
  *" apply "*) [[ ! -f "${SITUATION}/apply-fails" ]] ;;
  *" destroy "*)
    # Fails as often as the number in the file says.
    [[ ! -f "${SITUATION}/feature-in-use" ]] || exit 1
    left="$(cat "${SITUATION}/destroy-failures" 2>/dev/null || echo 0)"
    ((left == 0)) || { echo $((left - 1)) >"${SITUATION}/destroy-failures"; exit 1; } ;;
  "gcloud container fleet ingress disable --force"*) rm --force "${SITUATION}/feature-in-use" ;;
  "gcloud config config-helper"*) echo token ;;
  "gcloud container clusters get-credentials"*) touch "${KUBECONFIG}" ;;
  "gcloud secrets versions access"*) echo secret ;;
  "gcloud artifacts docker images describe"*) printf 'sha256:%064d\n' 1 ;;
  "gcloud artifacts docker tags list"*) printf 'sha256:%064d\n' 1 ;;
  "gcloud container binauthz attestations list"*) echo signature ;;
  "gcloud compute firewall-rules list"*) [[ ! -f "${SITUATION}/stray-firewall-rule" ]] || echo "gke-stray" ;;
  "gcloud compute firewall-rules delete"*) rm "${SITUATION}/stray-firewall-rule" ;;
  "gcloud sql instances list"*) [[ ! -f "${SITUATION}/database-remains" ]] || echo events-1 ;;
  "gcloud compute backend-services list"*) [[ ! -f "${SITUATION}/google-does-not-answer" ]] ;;
  "kubectl config get-contexts"*) printf 'apps-us-central1\napps-us-east1\n' ;;
  *" get namespaces "*) [[ ! -f "${SITUATION}/clusters-do-not-answer" ]] ;;
  *" get deployment "*)
    echo '{"metadata":{"generation":1},"status":{"observedGeneration":1,"replicas":2,"updatedReplicas":2,"readyReplicas":2}}' ;;
  "helm "*" status traffic") exit 1 ;;
  "helm "*"--namespace gateway list --short") echo public-gateway ;;
  "helm "*" list --short") echo traffic ;;
  "curl "*"/events") echo "401 " ;;
  "curl "*)
    # Works once and then fails twice, like a load balancer that has not started everywhere yet.
    count="$(grep --count '^curl .*/quote/SCHW$' "${CALLS}")"
    if [[ -f "${SITUATION}/address-starts-slowly" && ("${count}" -eq 2 || "${count}" -eq 3) ]]; then
      echo "502 "
    else
      echo "200 "
    fi ;;
esac
STANDIN
chmod +x "${WORK}/bin/stand-in"
for program in curl gcloud gke-gcloud-auth-plugin helm kubectl loginctl podman sleep systemctl terraform; do
  ln --symbolic stand-in "${WORK}/bin/${program}"
done
export PATH="${WORK}/bin:${PATH}" PLAN_FILE="${COPY}/session/platform.tfplan"
export PLATFORM_OUTPUT="${REPOSITORY_ROOT}/tests/session/platform_output.json"
# The regression test needs a running application, so it has no place here.
printf '#!/bin/sh\necho "check_regression.sh" >>"%s"\n' "${CALLS}" >"${COPY}/scripts/check_regression.sh"

readonly TIMER="${HOME}/.config/systemd/user/platform-teardown.timer"
failures=0

# Runs a script from the copy and checks whether it succeeds or fails, as expected.
expect() {
  local wanted="$1" result=success
  shift
  "${COPY}/scripts/$1" "${@:2}" >"${WORK}/log" 2>&1 </dev/null || result=failure
  check "the script ends with ${wanted}" test "${result}" == "${wanted}"
}
check() {
  local description="$1"
  shift
  if "$@"; then
    echo "  pass: ${description}"
  else
    echo "  FAIL: ${description}"
    sed 's/^/    /' "${WORK}/log"
    failures=$((failures + 1))
  fi
}
called() { grep --quiet --extended-regexp -- "$1" "${CALLS}"; }
not_called() { ! called "$1"; }
# Whether the first call that matches one pattern comes before the first that matches another.
in_order() {
  local first second
  first="$(grep --line-number --max-count=1 --extended-regexp -- "$1" "${CALLS}" | cut --delimiter=: --fields=1)"
  second="$(grep --line-number --max-count=1 --extended-regexp -- "$2" "${CALLS}" | cut --delimiter=: --fields=1)"
  [[ -n "${first}" && -n "${second}" && "${first}" -lt "${second}" ]]
}
scenario() {
  echo "$1"
  : >"${CALLS}"
  rm --force "${SITUATION:?}"/*
}

scenario "Nobody approves the cost"
expect failure session_start.sh 1.0.0
APPROVED_PROJECT=another-project expect failure session_start.sh 1.0.0
check "nothing is created" not_called ' apply '
check "no timer is set" test ! -e "${TIMER}"

scenario "A normal session starts"
APPROVED_PROJECT=test-project expect success session_start.sh 1.0.0
check "the teardown is planned before anything is created" in_order 'systemctl --user enable' ' apply '
check "the secondary cluster is installed before the primary" \
  in_order 'helm --kube-context apps-us-east1 .*install' 'helm --kube-context apps-us-central1 .*install traffic'
check "images are chosen by their digest" called 'image.digest=sha256:0+1 '
check "the timer exists" test -e "${TIMER}"

scenario "The public address works, fails again, and then stays up"
touch "${SITUATION}/address-starts-slowly"
APPROVED_PROJECT=test-project expect success session_start.sh 1.0.0
check "it waits for five good rounds in a row" \
  test "$(grep --count '^curl .*/quote/SCHW$' "${CALLS}")" -eq 8
check "the regression test comes after the wait" in_order '^curl ' '^check_regression.sh'

scenario "A normal session ends"
expect success session_stop.sh
check "the public entrance closes before the applications stop" \
  in_order 'helm .* uninstall public-gateway' 'helm .* uninstall traffic'
check "the load balancer goes before the clusters" in_order 'helm .* uninstall traffic' ' destroy '
check "the timer is removed" test ! -e "${TIMER}"
check "the settings are removed" test ! -e "${COPY}/session/settings.sh"
check "gcloud can read every search" not_called '^unreadable filter'

scenario "The creation fails halfway"
touch "${SITUATION}/apply-fails"
APPROVED_PROJECT=test-project expect failure session_start.sh 1.0.0
check "the teardown is still planned" test -e "${TIMER}"

scenario "Google leaves a firewall rule behind, so the first attempt fails"
echo 1 >"${SITUATION}/destroy-failures"
touch "${SITUATION}/stray-firewall-rule"
expect success session_stop.sh
check "the leftover is deleted" called 'firewall-rules delete gke-stray'
check "gcloud can read every search for leftovers" not_called '^unreadable filter'
check "the teardown is tried again" test "$(grep --count ' destroy ' "${CALLS}")" -eq 2

scenario "Google's controller has stopped, so the gateway feature stays in use"
APPROVED_PROJECT=test-project expect success session_start.sh 1.0.0
touch "${SITUATION}/feature-in-use"
expect success session_stop.sh
check "the feature is switched off only after the load balancer is deleted" \
  in_order 'compute backend-services list' 'fleet ingress disable --force'
check "the teardown is tried again" test "$(grep --count ' destroy ' "${CALLS}")" -eq 2

scenario "The clusters do not answer"
APPROVED_PROJECT=test-project expect success session_start.sh 1.0.0
touch "${SITUATION}/clusters-do-not-answer"
expect success session_stop.sh
check "the platform is deleted anyway" called ' destroy '

scenario "Every attempt fails"
APPROVED_PROJECT=test-project expect success session_start.sh 1.0.0
echo 9 >"${SITUATION}/destroy-failures"
expect failure session_stop.sh
check "the timer stays, so that it is tried again" test -e "${TIMER}"

scenario "A database is still there afterwards"
touch "${SITUATION}/database-remains"
expect failure session_stop.sh
check "the timer stays" test -e "${TIMER}"

scenario "Google does not answer a question"
touch "${SITUATION}/google-does-not-answer"
expect failure session_stop.sh
check "it does not claim that everything is gone" grep --quiet 'it is unknown whether anything is left' "${WORK}/log"

[[ "${failures}" -eq 0 ]] || { echo "${failures} checks failed."; exit 1; }
echo "All session tests passed."
