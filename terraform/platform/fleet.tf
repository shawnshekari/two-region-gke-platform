# Connects the clusters, so that one global load balancer can send requests to all of them.
# scripts/session_start.sh then creates the load balancer itself through Kubernetes.

# Names of accounts that Google and Kubernetes create. The grants below and in secrets.tf use them.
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

# Multi-cluster Services: joins the pods of one application in all clusters into one group, which the
# load balancer can send requests to.
resource "google_gke_hub_feature" "multi_cluster_services" {
  name       = "multiclusterservicediscovery"
  location   = "global"
  depends_on = [google_container_cluster.apps]
}

# Multi-cluster Gateway: creates the load balancer. It reads its settings only from the primary
# cluster. If the public address does not work, run kubectl describe gateway there.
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

# The next three are the rights that Google documents for these features. Google creates the accounts
# when a feature is switched on, so each grant has to wait for its feature. This one lets a program
# inside each cluster read the network settings.
resource "google_project_iam_member" "multi_cluster_importer" {
  project    = var.project_id
  role       = "roles/compute.networkViewer"
  member     = "${local.identity_pool}/ns/gke-mcs/sa/gke-mcs-importer"
  depends_on = [google_container_cluster.apps]
}

# Lets the first feature open the network paths between the load balancer and the pods.
resource "google_project_iam_member" "multi_cluster_services" {
  project    = var.project_id
  role       = "roles/multiclusterservicediscovery.serviceAgent"
  member     = "serviceAccount:service-${local.project_number}@gcp-sa-mcsd.iam.gserviceaccount.com"
  depends_on = [google_gke_hub_feature.multi_cluster_services]
}

# Lets the second feature read our routes and services from the clusters. The right is broad, but it
# is the one that Google requires.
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
