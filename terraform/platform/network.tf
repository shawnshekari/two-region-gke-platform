# One private network. Each region has separate subnets for its cluster, for load balancers and
# for operations. Nothing in it has a public address except the global load balancer.

locals {
  primary_region    = one([for name, region in var.regions : name if region.role == "primary"])
  secondary_regions = toset([for name, region in var.regions : name if region.role == "secondary"])

  # Each region divides its /16 range in the same way, so the parts can never overlap.
  subnets = {
    for name, region in var.regions : name => {
      pods           = cidrsubnet(region.ip_range, 1, 1) # x.x.128.0/17, for 128 nodes
      services       = cidrsubnet(region.ip_range, 4, 1) # x.x.16.0/20
      nodes          = cidrsubnet(region.ip_range, 6, 1) # x.x.4.0/22
      load_balancers = cidrsubnet(region.ip_range, 7, 1) # x.x.2.0/23
      operations     = cidrsubnet(region.ip_range, 8, 1) # x.x.1.0/24
    }
  }
}

resource "google_compute_network" "platform" {
  name                    = "platform"
  auto_create_subnetworks = false
  # Pods in every region can then use the one path to the database.
  routing_mode = "GLOBAL"
}

resource "google_compute_subnetwork" "cluster" {
  for_each = local.subnets

  name          = "gke-${var.regions[each.key].role == "primary" ? "primary" : each.key}-subnet"
  region        = each.key
  network       = google_compute_network.platform.id
  ip_cidr_range = each.value.nodes
  # Nodes have no public address, and still reach Google's services directly.
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = each.value.pods
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = each.value.services
  }
  # A record of who talked to whom. Half of the connections are enough to see patterns.
  log_config {
    aggregation_interval = "INTERVAL_5_MIN"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# Google's internal load balancers need a subnet of their own. The public one does not use it.
resource "google_compute_subnetwork" "load_balancers" {
  for_each = local.subnets

  name          = "load-balancers-${each.key}"
  region        = each.key
  network       = google_compute_network.platform.id
  ip_cidr_range = each.value.load_balancers
  purpose       = "REGIONAL_MANAGED_PROXY"
  role          = "ACTIVE"
}

# For administration and monitoring machines. It is empty, because we use hosted services.
resource "google_compute_subnetwork" "operations" {
  for_each = local.subnets

  name                     = "operations-${each.key}"
  region                   = each.key
  network                  = google_compute_network.platform.id
  ip_cidr_range            = each.value.operations
  private_ip_google_access = true

  log_config {
    aggregation_interval = "INTERVAL_5_MIN"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# Lets private nodes start connections to the internet. Nothing can connect to them through it.
resource "google_compute_router" "internet" {
  for_each = var.regions

  name    = "internet-${each.key}"
  region  = each.key
  network = google_compute_network.platform.id
}

resource "google_compute_router_nat" "internet" {
  for_each = var.regions

  name                               = "internet-${each.key}"
  region                             = each.key
  router                             = google_compute_router.internet[each.key].name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.cluster[each.key].id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# Google Cloud blocks incoming connections unless a rule allows them. GKE adds the rules that its
# control planes need. This one lets the load balancer and its health checks reach the pods.
resource "google_compute_firewall" "load_balancer_to_pods" {
  name        = "allow-load-balancer-to-pods"
  description = "The public load balancer and its health checks may reach the applications"
  network     = google_compute_network.platform.id
  direction   = "INGRESS"
  # Google publishes these two ranges. Its load balancers and health checks always use them.
  source_ranges           = ["130.211.0.0/22", "35.191.0.0/16"]
  target_service_accounts = [google_service_account.nodes.email]

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Google already blocks everything else, but without a record. This rule adds the record.
resource "google_compute_firewall" "deny_and_log" {
  name          = "deny-and-log-everything-else"
  description   = "Records every incoming connection that no other rule allows"
  network       = google_compute_network.platform.id
  direction     = "INGRESS"
  priority      = 65534
  source_ranges = ["0.0.0.0/0"]

  deny {
    protocol = "all"
  }
  log_config {
    metadata = "EXCLUDE_ALL_METADATA"
  }
}

# Private Service Access: a private path to services that Google runs for us, such as Cloud SQL.
resource "google_compute_global_address" "google_services" {
  name          = "google-services"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  network       = google_compute_network.platform.id
  address       = split("/", var.google_services_ip_range)[0]
  prefix_length = 16
}

resource "google_service_networking_connection" "google_services" {
  network                 = google_compute_network.platform.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.google_services.name]
  # Google keeps this connection in use for a while after the database is gone, and refuses to
  # delete it. It disappears together with the network.
  deletion_policy = "ABANDON"
}
