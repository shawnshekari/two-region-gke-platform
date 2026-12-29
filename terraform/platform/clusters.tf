# One GKE cluster in each region, all built in the same way. The node pools are separate, so that
# they can be changed without replacing the cluster.

data "google_project" "current" {
  project_id = var.project_id
}

locals {
  clusters = {
    for name, region in var.regions : name => {
      name     = "apps-${name}"
      location = var.regional_clusters ? name : region.zones[0]
    }
  }
  # GKE needs a date for the first maintenance window. This is the day of the week it falls on.
  first_maintenance_dates = {
    SU = "2026-01-04", MO = "2026-01-05", TU = "2026-01-06", WE = "2026-01-07",
    TH = "2026-01-08", FR = "2026-01-09", SA = "2026-01-10",
  }
}

# The nodes' own account. It may write logs and metrics and download images, and nothing else.
resource "google_service_account" "nodes" {
  account_id   = "gke-nodes"
  display_name = "GKE nodes"
}

resource "google_project_iam_member" "nodes" {
  for_each = toset(["roles/artifactregistry.reader", "roles/container.defaultNodeServiceAccount"])

  project = var.project_id
  role    = each.value
  member  = google_service_account.nodes.member
}

resource "google_container_cluster" "apps" {
  #checkov:skip=CKV_GCP_65:Kubernetes groups need a Google Workspace domain, and this project has none.
  #checkov:skip=CKV_GCP_69:The node pools below switch the metadata server on.
  for_each = local.clusters

  name                = each.value.name
  location            = each.value.location
  node_locations      = var.regional_clusters ? var.regions[each.key].zones : null
  deletion_protection = var.protect_from_deletion

  network         = google_compute_network.platform.id
  subnetwork      = google_compute_subnetwork.cluster[each.key].id
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }
  # Dataplane V2 enforces our network policies and can record each connection that it blocks.
  datapath_provider           = "ADVANCED_DATAPATH"
  enable_intranode_visibility = true

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
  }
  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.admin_networks
      content {
        display_name = cidr_blocks.key
        cidr_block   = cidr_blocks.value
      }
    }
  }
  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }

  # Pods get their own Google identity, so no key file exists anywhere.
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }
  secret_manager_config {
    enabled = true
  }
  binary_authorization {
    evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
  }
  security_posture_config {
    mode               = "BASIC"
    vulnerability_mode = "VULNERABILITY_DISABLED"
  }

  # The fleet is what lets one load balancer serve several clusters.
  fleet {
    project = var.project_id
  }
  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }
  addons_config {
    http_load_balancing {
      disabled = false
    }
    horizontal_pod_autoscaling {
      disabled = false
    }
  }

  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS", "APISERVER", "SCHEDULER", "CONTROLLER_MANAGER"]
  }
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false
    }
  }

  release_channel {
    channel = "REGULAR"
  }
  maintenance_policy {
    recurring_window {
      start_time = "${local.first_maintenance_dates[var.regions[each.key].maintenance_days[0]]}T05:00:00Z"
      end_time   = "${local.first_maintenance_dates[var.regions[each.key].maintenance_days[0]]}T11:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=${join(",", var.regions[each.key].maintenance_days)}"
    }
  }
  resource_labels = { role = var.regions[each.key].role }

  depends_on = [google_project_iam_member.nodes, google_compute_router_nat.internet]
}

locals {
  # Google's own pods prefer nodes with this mark, and no other pod may use them.
  system_pool_mark = { key = "components.gke.io/gke-managed-components", value = "true" }

  node_pools = merge([
    for region in keys(var.regions) : merge(
      { "${region} general" = { region = region, name = "general", nodes = var.nodes_per_cluster, system = false } },
      var.system_node_pool ? {
        "${region} system" = { region = region, name = "system", nodes = { minimum = 1, maximum = 3 }, system = true }
      } : {},
    )
  ]...)
}

resource "google_container_node_pool" "pool" {
  for_each = local.node_pools

  name     = each.value.name
  cluster  = google_container_cluster.apps[each.value.region].id
  location = google_container_cluster.apps[each.value.region].location

  autoscaling {
    total_min_node_count = each.value.nodes.minimum
    total_max_node_count = each.value.nodes.maximum
    location_policy      = "BALANCED"
  }
  management {
    auto_repair  = true
    auto_upgrade = true
  }
  # An upgrade adds a new node before it removes an old one.
  upgrade_settings {
    max_surge       = 1
    max_unavailable = 0
  }

  node_config {
    machine_type    = var.node_machine_type
    image_type      = "COS_CONTAINERD"
    disk_type       = "pd-balanced"
    disk_size_gb    = 50
    service_account = google_service_account.nodes.email
    # Access is limited by the account's roles. This older setting has to allow everything.
    oauth_scopes = ["https://www.googleapis.com/auth/cloud-platform"]

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
    # Pods see their own identity, and never the identity of the node.
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    metadata = {
      disable-legacy-endpoints = "true"
    }
    labels = each.value.system ? { (local.system_pool_mark.key) = local.system_pool_mark.value } : {}
    dynamic "taint" {
      for_each = each.value.system ? [local.system_pool_mark] : []
      content {
        key    = taint.value.key
        value  = taint.value.value
        effect = "NO_SCHEDULE"
      }
    }
  }
  lifecycle {
    # The autoscaler changes the number of nodes after creation.
    ignore_changes = [initial_node_count]
  }
}

# GKE only runs images that CI/CD has signed. Google's own system images are the exception.
resource "google_binary_authorization_policy" "signed_images_only" {
  global_policy_evaluation_mode = "ENABLE"

  default_admission_rule {
    evaluation_mode         = "REQUIRE_ATTESTATION"
    enforcement_mode        = "ENFORCED_BLOCK_AND_AUDIT_LOG"
    require_attestations_by = [var.attestor]
  }
}
