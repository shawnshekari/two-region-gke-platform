# Copies the logs that we analyse to BigQuery, and keeps all of them in one central bucket.
# Cloud Logging creates the BigQuery tables and columns itself, one table for each log name.

# Which logs are exported. If something is missing in BigQuery, test its filter in the Logs
# Explorer.
locals {
  # Each export has its own filter, so that one of them can change without touching the others.
  log_exports = {
    applications = <<-EOT
      resource.type="k8s_container" AND resource.labels.namespace_name="apps"
    EOT
    # Control plane, nodes and Kubernetes events, such as autoscaling. Audit logs and denied
    # connections have their own exports, so they are left out here to avoid copying them twice.
    clusters = <<-EOT
      resource.type=("k8s_cluster" OR "k8s_node" OR "k8s_pod" OR "k8s_control_plane_component")
      AND NOT log_id("policy-action") AND NOT logName:"cloudaudit.googleapis.com"
    EOT
    # Cloud Armor writes its decisions into the load balancer's log.
    load-balancer      = <<-EOT
      resource.type="http_load_balancer"
    EOT
    database           = <<-EOT
      resource.type="cloudsql_database" AND NOT logName:"cloudaudit.googleapis.com"
    EOT
    denied-connections = <<-EOT
      log_id("policy-action") AND jsonPayload.disposition="deny"
    EOT
    # Changes by administrators, changes by Google, and requests that a policy refused.
    administrator-changes = <<-EOT
      log_id("cloudaudit.googleapis.com/activity")
      OR log_id("cloudaudit.googleapis.com/system_event")
      OR log_id("cloudaudit.googleapis.com/policy")
    EOT
  }
}

# The place in BigQuery where all exported logs arrive. The queries and the dashboard read from it.
resource "google_bigquery_dataset" "logs" {
  #checkov:skip=CKV_GCP_81:Google encrypts the logs with its own keys. They hold no customer data.
  dataset_id  = "platform_logs"
  description = "Logs exported by Cloud Logging"
  location    = upper(var.multi_region)
  # Each daily partition is deleted when it reaches this age.
  default_partition_expiration_ms = var.log_retention_days * 24 * 60 * 60 * 1000
  delete_contents_on_destroy      = var.delete_logs_on_destroy
  depends_on                      = [google_project_service.required]
}

# The exports themselves, one for each filter above. A new one can miss log lines in its first
# minutes, without any error.
resource "google_logging_project_sink" "bigquery" {
  for_each = local.log_exports

  name                   = "bigquery-${each.key}"
  destination            = "bigquery.googleapis.com/${google_bigquery_dataset.logs.id}"
  filter                 = trimspace(each.value)
  unique_writer_identity = true

  bigquery_options {
    # One table per log, divided by day, is cheaper to query than one table per day.
    use_partitioned_tables = true
  }
}

# Google uses one account for all exports of a project, so one permission covers them all. Granting
# it once for each export would break the others as soon as one export was removed.
resource "google_bigquery_dataset_iam_member" "log_writer" {
  dataset_id = google_bigquery_dataset.logs.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = google_logging_project_sink.bigquery["applications"].writer_identity
}

# A second copy that can be searched in the Logs Explorer. BigQuery is better for counting, and this
# is better for reading single lines during an incident.
resource "google_logging_project_bucket_config" "central" {
  project        = var.project_id
  location       = "global"
  bucket_id      = "central"
  description    = "Everything that is exported to BigQuery, in a searchable form"
  retention_days = var.log_retention_days
  depends_on     = [google_project_service.required]
}

# Fills that bucket with everything that any of the filters above selects.
resource "google_logging_project_sink" "central" {
  name                   = "central-bucket"
  destination            = "logging.googleapis.com/${google_logging_project_bucket_config.central.id}"
  filter                 = join(" OR ", [for filter in values(local.log_exports) : "(${trimspace(filter)})"])
  unique_writer_identity = true
}
