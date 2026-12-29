# Every setting is checked here, so that a mistake stops the plan and never reaches Google Cloud.

variable "project_id" {
  description = "ID of the Google Cloud project that the foundation stack prepared."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be 6 to 30 lowercase letters, digits and dashes, and start with a letter."
  }
}

variable "attestor" {
  description = "Output 'attestor' of the foundation stack. GKE only runs images that it has signed."
  type        = string

  validation {
    condition     = can(regex("^projects/[^/]+/attestors/[^/]+$", var.attestor))
    error_message = "attestor must look like projects/PROJECT/attestors/NAME."
  }
}

variable "notification_channel" {
  description = "Output 'notification_channel' of the foundation stack. It receives the alerts."
  type        = string

  validation {
    condition     = can(regex("^projects/[^/]+/notificationChannels/[0-9]+$", var.notification_channel))
    error_message = "notification_channel must look like projects/PROJECT/notificationChannels/NUMBER."
  }
}

variable "regions" {
  description = <<-EOT
    The regions to run in. Each one gets its own cluster, subnets and internet gateway.
    ip_range is a private /16 range that the region divides among its subnets.
    maintenance_days are the days on which Google may upgrade the cluster.
  EOT
  type = map(object({
    role             = string
    zones            = list(string)
    ip_range         = string
    maintenance_days = list(string)
  }))
  default = {
    us-central1 = {
      role             = "primary"
      zones            = ["us-central1-a", "us-central1-b", "us-central1-c"]
      ip_range         = "10.10.0.0/16"
      maintenance_days = ["WE", "TH", "FR"]
    }
    # Its days come first in the week, so that a bad upgrade shows up here before the primary.
    us-east1 = {
      role             = "secondary"
      zones            = ["us-east1-b", "us-east1-c", "us-east1-d"]
      ip_range         = "10.20.0.0/16"
      maintenance_days = ["SU", "MO", "TU"]
    }
  }

  validation {
    condition = (
      length([for region in values(var.regions) : region if region.role == "primary"]) == 1 &&
      alltrue([for region in values(var.regions) : contains(["primary", "secondary"], region.role)])
    )
    error_message = "Exactly one region must have the role primary, and all others the role secondary."
  }
  validation {
    condition = alltrue(flatten([
      for name, region in var.regions : [
        length(region.zones) >= 1,
        [for zone in region.zones : can(regex("^${name}-[a-z]$", zone))],
      ]
    ]))
    error_message = "Each region needs at least one zone, and its zones must belong to it, such as us-east1-b."
  }
  validation {
    condition = alltrue([
      for region in values(var.regions) :
      can(cidrhost(region.ip_range, 0)) && can(regex("^10[.][0-9]+[.]0[.]0/16$", region.ip_range))
    ])
    error_message = "Each ip_range must look like 10.10.0.0/16."
  }
  validation {
    condition     = length(distinct([for region in values(var.regions) : region.ip_range])) == length(var.regions)
    error_message = "Two regions must not use the same ip_range."
  }
  validation {
    condition = alltrue([
      for region in values(var.regions) :
      length(region.maintenance_days) >= 3 &&
      length(setsubtract(region.maintenance_days, ["MO", "TU", "WE", "TH", "FR", "SA", "SU"])) == 0
    ])
    error_message = "maintenance_days needs at least three days, written as MO, TU, WE, TH, FR, SA or SU."
  }
}

variable "google_services_ip_range" {
  description = "Private /16 range for services that Google runs for us, such as the database."
  type        = string
  default     = "10.100.0.0/16"

  validation {
    condition = (
      can(cidrhost(var.google_services_ip_range, 0)) &&
      can(regex("^10[.][0-9]+[.]0[.]0/16$", var.google_services_ip_range))
    )
    error_message = "google_services_ip_range must look like 10.100.0.0/16."
  }
  validation {
    condition     = !contains([for region in values(var.regions) : region.ip_range], var.google_services_ip_range)
    error_message = "google_services_ip_range must not be the range of a region."
  }
}

variable "admin_networks" {
  description = "Addresses that may reach the cluster control planes, such as { office = \"203.0.113.7/32\" }."
  type        = map(string)

  validation {
    condition     = length(var.admin_networks) >= 1 && alltrue([for range in values(var.admin_networks) : can(cidrhost(range, 0))])
    error_message = "admin_networks needs at least one address range, such as 203.0.113.7/32."
  }
  validation {
    condition = alltrue([
      for range in values(var.admin_networks) : try(tonumber(split("/", range)[1]) >= 24, false)
    ])
    error_message = "An admin network may hold at most 256 addresses (/24), so that the control planes are never open to everyone."
  }
}

variable "regional_clusters" {
  description = "Spreads each cluster over all of its zones. Production needs this. Tests use one zone to save money."
  type        = bool
  default     = false
}

variable "node_machine_type" {
  description = "Machine type of the cluster nodes."
  type        = string
  default     = "e2-standard-2"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]*-[a-z]+(-[0-9]+)?$", var.node_machine_type))
    error_message = "node_machine_type must be a machine type such as e2-standard-2."
  }
}

variable "nodes_per_cluster" {
  description = "Fewest and most nodes in each cluster. The most must fit both release slots during a release."
  type = object({
    minimum = number
    maximum = number
  })
  default = { minimum = 2, maximum = 4 }

  validation {
    condition = (
      var.nodes_per_cluster.minimum >= 1 &&
      var.nodes_per_cluster.maximum >= var.nodes_per_cluster.minimum &&
      var.nodes_per_cluster.maximum <= 20
    )
    error_message = "nodes_per_cluster must have a minimum of at least 1 and a maximum from that minimum to 20."
  }
}

variable "system_node_pool" {
  description = "Adds separate nodes for Google's own pods, so that they do not compete with the applications."
  type        = bool
  default     = false
}

variable "database_tier" {
  description = "Machine type of the database."
  type        = string
  default     = "db-custom-1-3840"

  validation {
    # Google's uptime promise leaves out the smallest machine types, db-f1-micro and db-g1-small.
    condition     = can(regex("^db-(custom|perf-optimized)-", var.database_tier))
    error_message = "database_tier must be a db-custom or db-perf-optimized type."
  }
}

variable "database_edition" {
  description = "ENTERPRISE, which Google promises for 99.95% of the time, or ENTERPRISE_PLUS, with 99.99%."
  type        = string
  default     = "ENTERPRISE"

  validation {
    condition     = contains(["ENTERPRISE", "ENTERPRISE_PLUS"], var.database_edition)
    error_message = "database_edition must be ENTERPRISE or ENTERPRISE_PLUS."
  }
}

variable "database_standby" {
  description = "Keeps a standby database in a second zone. Production needs this."
  type        = bool
  default     = false
}

variable "database_replica" {
  description = "Keeps a copy of the database in each secondary region. Production needs this."
  type        = bool
  default     = false
}

variable "backup_location" {
  description = "Where database backups are kept. A multi-region outlives the loss of one region."
  type        = string
  default     = "us"

  validation {
    condition     = can(regex("^[a-z]+(-[a-z]+[0-9]+)?$", var.backup_location))
    error_message = "backup_location must be a multi-region such as us, or a region such as us-central1."
  }
}

variable "requests_per_minute_limit" {
  description = "Requests that one address may send per minute. The load tests send 3,000 from one address."
  type        = number
  default     = 6000

  validation {
    condition     = var.requests_per_minute_limit >= 60 && var.requests_per_minute_limit <= 1000000
    error_message = "requests_per_minute_limit must be 60 to 1000000."
  }
}

variable "domain_name" {
  description = "Public name of the applications, such as api.example.com. Without one, a self-signed certificate is used."
  type        = string
  default     = null

  validation {
    condition     = var.domain_name == null || can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?[.])+[a-z]{2,}$", var.domain_name))
    error_message = "domain_name must look like api.example.com, without a dot at the end."
  }
}

variable "protect_from_deletion" {
  description = "Refuses to delete the clusters and the database. Only temporary deployments switch it off."
  type        = bool
  default     = true
}
