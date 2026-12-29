# Every setting is checked here, so that a mistake stops the plan and never reaches Google Cloud.

variable "project_id" {
  description = "ID of the Google Cloud project."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be 6 to 30 lowercase letters, digits and dashes, and start with a letter."
  }
}

variable "billing_account" {
  description = "ID of the billing account, which looks like 000000-AAAAAA-000000."
  type        = string

  validation {
    condition     = can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account))
    error_message = "billing_account must look like 000000-AAAAAA-000000."
  }
}

variable "primary_region" {
  description = "Region of the primary cluster. The signing key is stored here."
  type        = string
  default     = "us-central1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.primary_region))
    error_message = "primary_region must be a region such as us-central1, and not a zone."
  }
}

variable "multi_region" {
  description = "Where images and exported logs are stored. A multi-region outlives the loss of one region."
  type        = string
  default     = "us"

  validation {
    condition     = contains(["us", "europe"], var.multi_region)
    error_message = "multi_region must be us or europe."
  }
}

variable "alert_email" {
  description = "Address that receives alerts and budget warnings."
  type        = string

  validation {
    condition     = can(regex("^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$", var.alert_email))
    error_message = "alert_email must be an email address."
  }
}

variable "monthly_budget_usd" {
  description = "Spending in US dollars per month that triggers warnings. It does not stop spending."
  type        = number
  default     = 25

  validation {
    condition     = var.monthly_budget_usd >= 1 && floor(var.monthly_budget_usd) == var.monthly_budget_usd
    error_message = "monthly_budget_usd must be a whole number of at least 1."
  }
}

variable "log_retention_days" {
  description = "How long exported logs are kept, in BigQuery and in the central log bucket."
  type        = number
  default     = 90

  validation {
    condition     = var.log_retention_days >= 1 && var.log_retention_days <= 3650
    error_message = "log_retention_days must be 1 to 3650."
  }
}

variable "delete_logs_on_destroy" {
  description = "Whether terraform destroy may delete the BigQuery dataset while it still holds logs."
  type        = bool
  default     = false
}

variable "role_members" {
  description = "Who holds each role, such as { dev = [\"group:developers@example.com\"] }."
  type        = map(list(string))
  default     = {}

  validation {
    condition     = length(setsubtract(keys(var.role_members), ["dev", "ops", "sre", "ci-cd"])) == 0
    error_message = "role_members may only name the roles dev, ops, sre and ci-cd."
  }
  validation {
    condition = alltrue([
      for member in flatten(values(var.role_members)) :
      can(regex("^(user|group|serviceAccount):[^@[:space:]]+@[^@[:space:]]+$", member))
    ])
    error_message = "Each member must look like user:, group: or serviceAccount: followed by an address."
  }
}

variable "role_testers" {
  description = "Who may act as each role's test account to prove what the role can and cannot do."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for member in var.role_testers :
      can(regex("^(user|group):[^@[:space:]]+@[^@[:space:]]+$", member))
    ])
    error_message = "Each tester must look like user: or group: followed by an address."
  }
}

variable "availability_target" {
  description = "Share of requests that must not fail with a server error, over 30 days."
  type        = number
  default     = 0.9995

  validation {
    condition     = var.availability_target > 0.9 && var.availability_target < 1
    error_message = "availability_target must be above 0.9 and below 1, such as 0.9995."
  }
}

variable "latency_target" {
  description = "Share of requests that must be answered within latency_limit_ms, over 30 days."
  type        = number
  default     = 0.99

  validation {
    condition     = var.latency_target > 0.5 && var.latency_target < 1
    error_message = "latency_target must be above 0.5 and below 1, such as 0.99."
  }
}

variable "latency_limit_ms" {
  description = "The longest time, in milliseconds, that our services may take for a fast answer."
  type        = number
  default     = 100

  validation {
    condition     = var.latency_limit_ms >= 1 && var.latency_limit_ms <= 60000
    error_message = "latency_limit_ms must be 1 to 60000."
  }
}

variable "new_project" {
  description = "Creates the project, in a new folder, instead of using one that exists. It needs an organization."
  type = object({
    organization_id = string
    folder_name     = string
  })
  default = null

  validation {
    condition     = var.new_project == null || can(regex("^[0-9]+$", var.new_project.organization_id))
    error_message = "new_project.organization_id must contain only digits."
  }
}
