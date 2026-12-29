# The account that Grafana Cloud uses to read our logs and metrics. It cannot change anything.

# Grafana Cloud runs outside Google Cloud, so it has to sign in with a key. The key is created by hand
# and deleted after the screenshot (see docs/setup.md). Terraform would keep it in its state file.
resource "google_service_account" "grafana" {
  account_id   = "grafana-reader"
  display_name = "Grafana Cloud, read only"
  depends_on   = [google_project_service.required]
}

# In the whole project, it may read metrics and run queries. Running a query gives no access to data.
# If a panel says "permission denied", check these two and the dataset below.
resource "google_project_iam_member" "grafana" {
  for_each = toset(["roles/bigquery.jobUser", "roles/monitoring.viewer"])

  project = var.project_id
  role    = each.key
  member  = google_service_account.grafana.member
}

# The only data that it may read is the dataset with the exported logs.
resource "google_bigquery_dataset_iam_member" "grafana" {
  dataset_id = google_bigquery_dataset.logs.dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = google_service_account.grafana.member
}
