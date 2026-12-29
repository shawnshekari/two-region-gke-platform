# Who may do what in Google Cloud. docs/PLAN.md explains the four roles under "Access control".

# The rights of each role, and the lists that the grants below are built from. To change what a role
# may do, edit role_permissions. To change who holds a role, set role_members in terraform.tfvars.
locals {
  # Rights in the whole project. Rights on a single dataset or key are further down.
  role_permissions = {
    # Views applications, logs and dashboards. container.viewer cannot read Kubernetes secrets.
    dev = [
      "roles/artifactregistry.reader",
      "roles/bigquery.jobUser",
      "roles/cloudprofiler.user",
      "roles/cloudtrace.user",
      "roles/container.viewer",
      "roles/errorreporting.viewer",
      "roles/logging.viewer",
      "roles/monitoring.viewer",
    ]
    # Manages clusters, the network and the database, but nothing inside the clusters.
    ops = [
      "roles/cloudsql.admin",
      "roles/compute.networkAdmin",
      "roles/container.clusterAdmin",
      "roles/logging.viewer",
      "roles/monitoring.editor",
    ]
    # Releases, rolls back and runs failovers.
    sre = [
      "roles/bigquery.jobUser",
      "roles/cloudtrace.user",
      "roles/container.developer",
      "roles/errorreporting.user",
      "roles/logging.viewer",
      "roles/monitoring.editor",
    ]
    # Uploads images and deploys.
    ci-cd = [
      "roles/container.developer",
    ]
  }
  # One entry for each pair of role and right, such as "dev roles/logging.viewer".
  project_grants = merge([
    for role, permissions in local.role_permissions : {
      for permission in permissions : "${role} ${permission}" => { role = role, permission = permission }
    }
  ]...)

  # Each role is held by its own test account and by the people that role_members names.
  role_holders = {
    for role in keys(local.role_permissions) : role => concat(
      ["serviceAccount:${google_service_account.role[role].email}"],
      lookup(var.role_members, role, []),
    )
  }
  # The keys use the names from the settings, because account addresses are not known in advance.
  holder_names = {
    for role in keys(local.role_permissions) : role => concat(["test account"], lookup(var.role_members, role, []))
  }
  # One entry for each pair and each person or account that holds the role.
  member_grants = merge([
    for name, grant in local.project_grants : {
      for position, holder in local.holder_names[grant.role] :
      "${name} ${holder}" => merge(grant, { position = position })
    }
  ]...)
}

# One account for each role. It has no key. A tester borrows its identity for a short time.
resource "google_service_account" "role" {
  for_each = local.role_permissions

  account_id   = "role-${each.key}"
  display_name = "Test account for the ${each.key} role"
  depends_on   = [google_project_service.required]
}

# Lets the people in role_testers act as a role for a short time, to prove what it can and cannot
# do.
resource "google_service_account_iam_member" "tester" {
  for_each = {
    for pair in setproduct(keys(local.role_permissions), var.role_testers) :
    "${pair[0]} ${pair[1]}" => { role = pair[0], tester = pair[1] }
  }

  service_account_id = google_service_account.role[each.value.role].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = each.value.tester
}

# Gives every holder of a role the rights of that role in this project. If somebody is refused
# something, look here first: the names in the plan show the role, the right and the person.
resource "google_project_iam_member" "role" {
  for_each = local.member_grants

  project = var.project_id
  role    = each.value.permission
  member  = local.role_holders[each.value.role][each.value.position]
}

# Google has no ready-made role that allows a database failover but nothing else.
resource "google_project_iam_custom_role" "database_failover" {
  role_id     = "databaseFailover"
  title       = "Database failover"
  description = "Switch to the database standby, or promote the replica. No access to data."
  permissions = [
    "cloudsql.instances.failover",
    "cloudsql.instances.get",
    "cloudsql.instances.list",
    "cloudsql.instances.promoteReplica",
  ]
  depends_on = [google_project_service.required]
}

# Gives that right to SREs, who run the failovers. Developers and CI/CD do not get it.
resource "google_project_iam_member" "database_failover" {
  for_each = { for position, holder in local.holder_names.sre : holder => position }

  project = var.project_id
  role    = google_project_iam_custom_role.database_failover.id
  member  = local.role_holders.sre[each.value]
}

# Developers and SREs may read the exported logs.
resource "google_bigquery_dataset_iam_member" "log_reader" {
  for_each = merge([
    for role in ["dev", "sre"] : {
      for position, holder in local.holder_names[role] :
      "${role} ${holder}" => { role = role, position = position }
    }
  ]...)

  dataset_id = google_bigquery_dataset.logs.dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = local.role_holders[each.value.role][each.value.position]
}

# Only CI/CD may upload images, and only to this repository.
resource "google_artifact_registry_repository_iam_member" "image_writer" {
  for_each = { for position, holder in local.holder_names.ci-cd : holder => position }

  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.writer"
  member     = local.role_holders.ci-cd[each.value]
}
