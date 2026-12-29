# Passwords and keys. Terraform creates each one and stores it in Secret Manager, but never
# writes it to its own state file.

# The list of secrets, and the grants that follow from it.
locals {
  # Who may read each secret. Everyone else, including Ops, is refused.
  secrets = {
    events-api-database-password  = ["events-api", "events-api-migrations"]
    events-api-migration-password = ["events-api-migrations"]
    events-api-key                = ["events-api"]
    # Marks test transactions. The applications only get its fingerprint, so none of them is named.
    test-transaction-key = []
  }
  secret_readers = merge([
    for secret, readers in local.secrets : {
      for reader in readers : "${secret} ${reader}" => { secret = secret, reader = reader }
    }
  ]...)
}

# Invents the values. "Ephemeral" means that Terraform forgets them after the run. It invents new
# ones each time, but only uses them when the version number below changes.
ephemeral "random_password" "secret" {
  for_each = local.secrets

  length = 40
  # Symbols add nothing at this length, and some programs mishandle them.
  special = false
}

# An entry in Secret Manager for each secret. Google keeps copies in several regions.
resource "google_secret_manager_secret" "secret" {
  for_each = local.secrets

  secret_id = each.key
  replication {
    auto {}
  }
}

# Stores the values. To replace all of them, increase the version number.
resource "google_secret_manager_secret_version" "secret" {
  for_each = local.secrets

  secret                 = google_secret_manager_secret.secret[each.key].id
  secret_data_wo         = ephemeral.random_password.secret[each.key].result
  secret_data_wo_version = 1
}

# Lets each application read its own secrets and no others. If a pod hangs in ContainerCreating with
# a message about secrets, check these grants.
resource "google_secret_manager_secret_iam_member" "application" {
  for_each = local.secret_readers

  secret_id  = google_secret_manager_secret.secret[each.value.secret].id
  role       = "roles/secretmanager.secretAccessor"
  member     = local.application_identities[each.value.reader]
  depends_on = [google_container_cluster.apps]
}

# The CI/CD account tests each release, so it needs the test key and a key for events-api.
resource "google_secret_manager_secret_iam_member" "ci_cd" {
  for_each = toset(["test-transaction-key", "events-api-key"])

  secret_id = google_secret_manager_secret.secret[each.value].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:role-ci-cd@${var.project_id}.iam.gserviceaccount.com"
}
