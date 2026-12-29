# scripts/cloud_common.sh reads these to deploy to the clusters.

output "clusters" {
  description = "Name, location and role of each cluster."
  value = {
    for region, cluster in google_container_cluster.apps : region => {
      name     = cluster.name
      location = cluster.location
      role     = var.regions[region].role
    }
  }
}

output "public_address" {
  description = "Address of the global load balancer."
  value       = google_compute_global_address.public.address
}

output "public_url" {
  description = "Where the applications answer."
  value       = "https://${coalesce(var.domain_name, google_compute_global_address.public.address)}"
}

output "public_certificate" {
  description = "Our self-signed certificate, which test programs have to trust. Empty with a domain name."
  value       = join("", tls_self_signed_cert.public[*].cert_pem)
}

output "gateway" {
  description = "Names that the Kubernetes Gateway refers to."
  value = {
    address         = google_compute_global_address.public.name
    certificate     = one(concat(google_compute_ssl_certificate.self_signed[*].name, google_compute_managed_ssl_certificate.public[*].name))
    ssl_policy      = google_compute_ssl_policy.public.name
    security_policy = google_compute_security_policy.public.name
  }
}

output "database" {
  description = "Where the applications find the database."
  value = {
    instance = google_sql_database_instance.primary.name
    host     = google_sql_database_instance.primary.private_ip_address
    network  = var.google_services_ip_range
    replicas = { for region, replica in google_sql_database_instance.replica : region => replica.private_ip_address }
  }
}

output "network" {
  description = "Name of the network. The teardown looks here for leftovers."
  value       = google_compute_network.platform.name
}
