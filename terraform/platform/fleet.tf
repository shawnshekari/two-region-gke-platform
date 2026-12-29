# Connects the clusters, so that one global load balancer can send requests to all of them.
# scripts/session_start.sh then creates the load balancer itself through Kubernetes.

locals {
  # Kubernetes accounts of the applications, as Google Cloud sees them. They are the same in all
  # clusters, because the clusters share one identity pool.
  identity_pool = join("/", [
    "principal://iam.googleapis.com/projects/${data.google_project.current.number}",
    "locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog/subject",
  ])
  application_identities = {
    for name in ["quotes-api", "events-api", "events-api-migrations"] :
    name => "${local.identity_pool}/ns/apps/sa/${name}"
  }
  project_number = data.google_project.current.number
}

# Makes a service of one cluster known to the others.
resource "google_gke_hub_feature" "multi_cluster_services" {
  name       = "multiclusterservicediscovery"
  location   = "global"
  depends_on = [google_container_cluster.apps]
}

# Creates the load balancer. It reads its settings only from the primary cluster.
resource "google_gke_hub_feature" "multi_cluster_gateway" {
  name     = "multiclusteringress"
  location = "global"
  spec {
    multiclusteringress {
      config_membership = join("/", [
        "projects/${var.project_id}/locations/${google_container_cluster.apps[local.primary_region].fleet[0].membership_location}",
        "memberships/${google_container_cluster.apps[local.primary_region].fleet[0].membership_id}",
      ])
    }
  }
  depends_on = [google_gke_hub_feature.multi_cluster_services]
}

# The rights that Google documents for these two features. Google creates both accounts when the
# features are switched on.
resource "google_project_iam_member" "multi_cluster_importer" {
  project    = var.project_id
  role       = "roles/compute.networkViewer"
  member     = "${local.identity_pool}/ns/gke-mcs/sa/gke-mcs-importer"
  depends_on = [google_container_cluster.apps]
}

resource "google_project_iam_member" "multi_cluster_services" {
  project    = var.project_id
  role       = "roles/multiclusterservicediscovery.serviceAgent"
  member     = "serviceAccount:service-${local.project_number}@gcp-sa-mcsd.iam.gserviceaccount.com"
  depends_on = [google_gke_hub_feature.multi_cluster_services]
}

resource "google_project_iam_member" "multi_cluster_gateway" {
  #checkov:skip=CKV_GCP_42:Google's gateway service needs this documented right to work.
  project    = var.project_id
  role       = "roles/container.admin"
  member     = "serviceAccount:service-${local.project_number}@gcp-sa-multiclusteringress.iam.gserviceaccount.com"
  depends_on = [google_gke_hub_feature.multi_cluster_gateway]
}

# The applications may send traces and profiles. The schema job needs neither.
resource "google_project_iam_member" "application_telemetry" {
  for_each = {
    for pair in setproduct(["quotes-api", "events-api"], ["roles/cloudtrace.agent", "roles/cloudprofiler.agent"]) :
    "${pair[0]} ${pair[1]}" => { application = pair[0], role = pair[1] }
  }

  project    = var.project_id
  role       = each.value.role
  member     = local.application_identities[each.value.application]
  depends_on = [google_container_cluster.apps]
}
