# Fixed versions, so that the same code gives the same result later and on other computers.
terraform {
  # Write-only settings, which keep passwords out of the state file, need version 1.11.
  required_version = ">= 1.11, < 2.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9.1"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4.2"
    }
  }
}

# Works in our project, and counts all requests to Google against that project.
provider "google" {
  project               = var.project_id
  region                = local.primary_region
  billing_project       = var.project_id
  user_project_override = true
}
