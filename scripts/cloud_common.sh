#!/usr/bin/env bash
# Settings and helpers for the scripts that create, check and remove the Google Cloud session.
export TARGET=cloud
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

readonly FOUNDATION="${REPOSITORY_ROOT}/terraform/foundation"
readonly PLATFORM="${REPOSITORY_ROOT}/terraform/platform"
# The platform is deleted automatically after this time, even if nobody remembers to do it.
# shellcheck disable=SC2034 # Used by the scripts that load this file.
readonly SESSION_HOURS=6
readonly TEARDOWN_UNIT="platform-teardown"
readonly UNIT_FOLDER="${HOME}/.config/systemd/user"

# Signs Terraform in as the person who is signed in to gcloud. A sign-in lasts one hour, so a fresh
# one is requested. Otherwise it could end in the middle of a change.
sign_in() {
  GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud config config-helper --min-expiry=55m \
    --format='value(credential.access_token)')" || fail "You are not signed in. Run: gcloud auth login"
  [[ -n "${GOOGLE_OAUTH_ACCESS_TOKEN}" ]] || fail "You are not signed in. Run: gcloud auth login"
  export GOOGLE_OAUTH_ACCESS_TOKEN
}

foundation_output() {
  terraform -chdir="${FOUNDATION}" output -raw "$1" ||
    fail "The foundation stack has no output named $1. See docs/setup.md."
}

# Takes the settings that both stacks share from the foundation, so that they cannot disagree.
load_foundation() {
  [[ -f "${FOUNDATION}/terraform.tfstate" ]] || fail "The foundation does not exist yet. See docs/setup.md."
  IMAGE_REPOSITORY="$(foundation_output image_repository)"
  TF_VAR_attestor="$(foundation_output attestor)"
  TF_VAR_notification_channel="$(foundation_output notification_channel)"
  # The address looks like us-docker.pkg.dev/PROJECT/applications.
  PROJECT_ID="$(cut --delimiter=/ --fields=2 <<<"${IMAGE_REPOSITORY}")"
  TF_VAR_project_id="${PROJECT_ID}"
  export IMAGE_REPOSITORY PROJECT_ID TF_VAR_attestor TF_VAR_notification_channel TF_VAR_project_id
}

platform_terraform() {
  terraform -chdir="${PLATFORM}" "$@"
}

# Prints the results of a gcloud list command for our project, one per line.
cloud_list() {
  gcloud "$@" --project "${PROJECT_ID}" --quiet
}

# Installs a timer on this computer that runs the teardown. Unlike a waiting program, it survives a
# restart, and it runs as soon as possible if the computer was off at the planned time.
arm_teardown() {
  local teardown_time
  teardown_time="$(date --utc --date="+${SESSION_HOURS} hours" '+%Y-%m-%d %H:%M:%S UTC')"
  [[ "$(loginctl show-user "$(id --user --name)" --property=Linger --value)" == "yes" ]] ||
    fail "Timers stop when you log out. Run this once: loginctl enable-linger"
  mkdir --parents "${UNIT_FOLDER}"
  cat >"${UNIT_FOLDER}/${TEARDOWN_UNIT}.service" <<UNIT
[Unit]
Description=Delete the Google Cloud platform of the take-home project

[Service]
Type=oneshot
TimeoutStartSec=3h
Environment="PATH=${PATH}"
ExecStart="${REPOSITORY_ROOT}/scripts/session_stop.sh"
# Everything that still exists costs money, so a failed teardown is repeated until it succeeds.
Restart=on-failure
RestartSec=15min
StandardOutput=append:${SESSION_FOLDER}/teardown.log
StandardError=append:${SESSION_FOLDER}/teardown.log
UNIT
  cat >"${UNIT_FOLDER}/${TEARDOWN_UNIT}.timer" <<UNIT
[Unit]
Description=Delete the Google Cloud platform at the end of the session

[Timer]
OnCalendar=${teardown_time}
Persistent=true

[Install]
WantedBy=timers.target
UNIT
  systemctl --user daemon-reload
  systemctl --user enable --now "${TEARDOWN_UNIT}.timer" 2>/dev/null
  systemctl --user is-active --quiet "${TEARDOWN_UNIT}.timer" || fail "The teardown timer did not start."
  log_info "The platform will be deleted at ${teardown_time}, unless you do it earlier."
  log_warning "This computer has to stay on and awake until then."
}

disarm_teardown() {
  [[ -f "${UNIT_FOLDER}/${TEARDOWN_UNIT}.timer" ]] || return 0
  systemctl --user disable --now "${TEARDOWN_UNIT}.timer" 2>/dev/null
  rm --force "${UNIT_FOLDER}/${TEARDOWN_UNIT}.timer" "${UNIT_FOLDER}/${TEARDOWN_UNIT}.service"
  systemctl --user daemon-reload
  log_info "The teardown timer is removed."
}
