# Fixed versions, so that the same code gives the same result later and on other computers.
terraform {
  required_version = ">= 1.9, < 2.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12.0"
    }
  }
}

# The budget service needs to be told which project pays for its API calls.
provider "google" {
  project               = var.project_id
  region                = var.primary_region
  billing_project       = var.project_id
  user_project_override = true
}
