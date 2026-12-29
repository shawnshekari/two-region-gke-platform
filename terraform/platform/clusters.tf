# One GKE cluster in each region, all built in the same way. The node pools are separate, so that
# they can be changed without replacing the cluster.

# Looks up the project's number, which the accounts in fleet.tf need.
data "google_project" "current" {
  project_id = var.project_id
}

# The name and place of each cluster, and the dates for its upgrades.
locals {
  # A cluster in one zone is cheaper. A regional one survives the loss of a zone.
  clusters = {
    for name, region in var.regions : name => {
      name     = "apps-${name}"
      location = var.regional_clusters ? name : region.zones[0]
    }
  }
  # GKE wants a date for the first maintenance window, and not only a day of the week. These are the
  # dates of one ordinary week.
  first_maintenance_dates = {
    SU = "2026-01-04", MO = "2026-01-05", TU = "2026-01-06", WE = "2026-01-07",
    TH = "2026-01-08", FR = "2026-01-09", SA = "2026-01-10",
  }
}

# The nodes' own account. Google's default account can often change almost anything in the
# project, so a break-in on one node could become a break-in everywhere.
resource "google_service_account" "nodes" {
  account_id   = "gke-nodes"
  display_name = "GKE nodes"
}

# The two rights that nodes need: download images, and write their logs and metrics. If pods show
# ImagePullBackOff, check the first one.
resource "google_project_iam_member" "nodes" {
  for_each = toset(["roles/artifactregistry.reader", "roles/container.defaultNodeServiceAccount"])

  project = var.project_id
  role    = each.value
  member  = google_service_account.nodes.member
}

# The clusters. One entry in the regions setting creates one cluster.
resource "google_container_cluster" "apps" {
  #checkov:skip=CKV_GCP_65:Kubernetes groups need a Google Workspace domain, and this project has none.
  #checkov:skip=CKV_GCP_69:The node pools below switch the metadata server on.
  for_each = local.clusters

  name                = each.value.name
  location            = each.value.location
  node_locations      = var.regional_clusters ? var.regions[each.key].zones : null
  deletion_protection = var.protect_from_deletion

  # Which addresses the cluster uses. The names "pods" and "services" are the ranges in network.tf.
  network         = google_compute_network.platform.id
  subnetwork      = google_compute_subnetwork.cluster[each.key].id
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }
  # Dataplane V2 enforces our network policies and can record each connection that it blocks. The
  # second setting also shows traffic between two pods on the same node in the flow logs.
  datapath_provider           = "ADVANCED_DATAPATH"
  enable_intranode_visibility = true

  # Nodes have no public address. The control plane keeps one, so that we can manage the cluster
  # from outside, but it only answers the addresses in admin_networks. If kubectl times out, your
  # own address has probably changed.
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
  # People sign in with their Google account. A client certificate could not be taken away again.
  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }

  # Workload Identity: pods get their own Google identity, so no key file exists anywhere.
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }
  # Lets pods read their passwords from Secret Manager as files. See secrets.tf.
  secret_manager_config {
    enabled = true
  }
  # Applies the rule at the end of this file: only signed images may run.
  binary_authorization {
    evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
  }
  # Google points out risky settings of our pods, free of charge. Its search for known weaknesses is
  # off, because our own checks already do that for each change.
  security_posture_config {
    mode               = "BASIC"
    vulnerability_mode = "VULNERABILITY_DISABLED"
  }

  # The fleet is the group of clusters that one load balancer can serve. See fleet.tf.
  fleet {
    project = var.project_id
  }
  # Installs the Gateway API, which our traffic rules are written in.
  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }
  # The load balancer needs the first add-on, and autoscaling needs the second.
  addons_config {
    http_load_balancing {
      disabled = false
    }
    horizontal_pod_autoscaling {
      disabled = false
    }
  }

  # Sends the logs of the system, our applications and the control plane to Cloud Logging. The
  # exports in the foundation stack then copy them to BigQuery.
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS", "APISERVER", "SCHEDULER", "CONTROLLER_MANAGER"]
  }
  # The free system metrics contain everything that our dashboard shows, such as CPU, memory and pod
  # restarts. Managed Prometheus would charge for each measurement.
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false
    }
  }

  # Google upgrades the cluster by itself, to versions that are already proven elsewhere.
  release_channel {
    channel = "REGULAR"
  }
  # Upgrades happen only at night in the US, on the days that this region allows.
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

# Which groups of machines exist in each cluster.
locals {
  # Google's own pods prefer nodes with this mark, and no other pod may use them.
  system_pool_mark = { key = "components.gke.io/gke-managed-components", value = "true" }

  # Every cluster gets a general pool. The system pool is added when system_node_pool is on.
  node_pools = merge([
    for region in keys(var.regions) : merge(
      { "${region} general" = { region = region, name = "general", nodes = var.nodes_per_cluster, system = false } },
      var.system_node_pool ? {
        "${region} system" = { region = region, name = "system", nodes = { minimum = 1, maximum = 3 }, system = true }
      } : {},
    )
  ]...)
}

# The machines that run the pods. If pods stay in the state Pending, the pool has probably reached
# its largest size, which nodes_per_cluster sets.
resource "google_container_node_pool" "pool" {
  for_each = local.node_pools

  name     = each.value.name
  cluster  = google_container_cluster.apps[each.value.region].id
  location = google_container_cluster.apps[each.value.region].location

  # How many nodes to start with in each zone. Without this, a pool starts empty, and everything has to
  # wait until the autoscaler notices.
  initial_node_count = ceil(each.value.nodes.minimum / (var.regional_clusters ? length(var.regions[each.value.region].zones) : 1))
  # Adds a node when pods do not fit, and removes one when it is no longer needed.
  autoscaling {
    total_min_node_count = each.value.nodes.minimum
    total_max_node_count = each.value.nodes.maximum
    location_policy      = "BALANCED"
  }
  # Google replaces broken nodes and keeps them on the same version as the cluster.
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

    # The machine refuses to start if its system software was changed.
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
    # Pods see their own identity, and never the identity of the node.
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    # Switches off an old, unprotected way to ask for the identity of a machine.
    metadata = {
      disable-legacy-endpoints = "true"
    }
    # The mark for the system pool. The label attracts Google's pods, and the taint keeps ours away.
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

# GKE only runs images that CI/CD has signed. Google's own system images are the exception. If a pod
# is refused with "denied by attestor", run scripts/publish_images.sh for its version.
resource "google_binary_authorization_policy" "signed_images_only" {
  global_policy_evaluation_mode = "ENABLE"

  default_admission_rule {
    evaluation_mode         = "REQUIRE_ATTESTATION"
    enforcement_mode        = "ENFORCED_BLOCK_AND_AUDIT_LOG"
    require_attestations_by = [var.attestor]
  }
}
