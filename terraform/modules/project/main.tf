# Creates a folder and a project inside an organization. It is off by default, and it has not
# been applied for this assignment, because the test project does not belong to an organization.

terraform {
  required_version = ">= 1.9, < 2.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12.0"
    }
  }
}

variable "project_id" {
  description = "ID of the new project. The foundation stack has already checked it."
  type        = string
}

variable "organization_id" {
  description = "Number of the organization that will own the folder."
  type        = string
}

variable "folder_name" {
  description = "Name of the new folder."
  type        = string

  validation {
    condition     = length(var.folder_name) >= 3 && length(var.folder_name) <= 30
    error_message = "folder_name must be 3 to 30 characters long."
  }
}

variable "billing_account" {
  description = "Billing account that pays for the project."
  type        = string
}

# The folder. Company-wide rules can be set on it, and every project inside inherits them.
resource "google_folder" "this" {
  display_name = var.folder_name
  parent       = "organizations/${var.organization_id}"
}

# The project, connected to the account that pays for it.
resource "google_project" "this" {
  #checkov:skip=CKV2_GCP_5:Logs of who read data are discussed in docs/design-decisions.md.
  name            = var.project_id
  project_id      = var.project_id
  folder_id       = google_folder.this.name
  billing_account = var.billing_account
  # The default network has open firewall rules. The platform stack creates its own network.
  auto_create_network = false
}
