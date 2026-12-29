# Checks the foundation stack without Google Cloud. The provider is simulated, so nothing is
# created and no account is needed. Run it with: terraform test

mock_provider "google" {
  mock_data "google_kms_crypto_key_version" {
    defaults = {
      id         = "projects/test-project/locations/us-central1/keyRings/r/cryptoKeys/k/cryptoKeyVersions/1"
      public_key = [{ pem = "test", algorithm = "ECDSA_P256_SHA256" }]
    }
  }
  mock_data "google_project" {
    defaults = { number = "123456789012" }
  }
}

variables {
  project_id      = "test-project"
  billing_account = "000000-AAAAAA-000000"
  alert_email     = "alerts@example.com"
  role_members    = { dev = ["group:developers@example.com"] }
  role_testers    = ["user:tester@example.com"]
}

run "roles_get_only_what_they_need" {
  command = plan

  assert {
    condition     = length(setintersection(local.role_permissions.dev, ["roles/editor", "roles/owner", "roles/container.developer", "roles/secretmanager.secretAccessor"])) == 0
    error_message = "Developers must not be able to change production or read secrets."
  }
  assert {
    condition = alltrue([
      for permission in flatten(values(local.role_permissions)) :
      !contains(["roles/owner", "roles/editor", "roles/viewer"], permission) && !can(regex("(?i)iam|securityAdmin", permission))
    ])
    error_message = "No role may use a broad basic role or change who has access."
  }
  assert {
    condition     = contains(keys(google_project_iam_member.role), "dev roles/container.viewer group:developers@example.com")
    error_message = "The people named in role_members must receive the rights of their role."
  }
  assert {
    condition     = length(google_service_account_iam_member.tester) == 4
    error_message = "The tester must be able to act as all four roles."
  }
}

run "every_log_export_can_write" {
  command = plan

  assert {
    condition     = keys(google_bigquery_dataset_iam_member.log_writer) == keys(google_logging_project_sink.bigquery)
    error_message = "Each export needs permission to write, or its logs are lost."
  }
  assert {
    condition     = alltrue([for sink in google_logging_project_sink.bigquery : sink.bigquery_options[0].use_partitioned_tables])
    error_message = "Every export must use partitioned tables."
  }
}

run "both_burn_alerts_need_two_periods" {
  command = plan

  assert {
    condition = alltrue([
      for alert in google_monitoring_alert_policy.error_budget : alert.combiner == "AND" && length(alert.conditions) == 2
    ])
    error_message = "A burn alert must need both its long and its short period."
  }
}

run "an_existing_project_is_used_by_default" {
  command = plan

  assert {
    condition     = length(module.project) == 0
    error_message = "A project must only be created when new_project is set."
  }
}

run "wrong_settings_are_refused" {
  command = plan

  variables {
    project_id          = "Not A Project"
    billing_account     = "123"
    primary_region      = "us-central1-a"
    multi_region        = "mars"
    alert_email         = "nobody"
    monthly_budget_usd  = 0
    log_retention_days  = 0
    role_members        = { admin = ["everyone"] }
    role_testers        = ["allUsers"]
    availability_target = 1
    latency_target      = 0
    latency_limit_ms    = 0
    new_project         = { organization_id = "example.com", folder_name = "apps" }
  }

  expect_failures = [
    var.project_id, var.billing_account, var.primary_region, var.multi_region, var.alert_email,
    var.monthly_budget_usd, var.log_retention_days, var.role_members, var.role_testers,
    var.availability_target, var.latency_target, var.latency_limit_ms, var.new_project,
  ]
}
