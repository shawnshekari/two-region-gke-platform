# Uses an existing project unless new_project is set, and switches on the services we need.

# Creates a new folder and project. It is off by default, because it needs an organization and the
# project for this assignment belongs to a person.
module "project" {
  source = "../modules/project"
  count  = var.new_project == null ? 0 : 1

  project_id      = var.project_id
  organization_id = var.new_project.organization_id
  folder_name     = var.new_project.folder_name
  billing_account = var.billing_account
}

# Looks up the project's number, which some settings need instead of its name.
data "google_project" "current" {
  project_id = var.project_id
  depends_on = [module.project]
}

# The Google services that both stacks use.
locals {
  # The platform stack needs some of these. They are all here, because a service that was just
  # switched on can take minutes before it works.
  services = toset([
    "artifactregistry.googleapis.com",
    "bigquery.googleapis.com",
    "billingbudgets.googleapis.com",
    "binaryauthorization.googleapis.com",
    "cloudbilling.googleapis.com",
    "cloudkms.googleapis.com",
    "cloudprofiler.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "cloudtrace.googleapis.com",
    "clouderrorreporting.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "containeranalysis.googleapis.com",
    "dns.googleapis.com",
    "gkehub.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "multiclusteringress.googleapis.com",
    "multiclusterservicediscovery.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "sqladmin.googleapis.com",
    "trafficdirector.googleapis.com",
  ])
}

# Switches each service on. An error that says "API has not been used" means that one is missing
# here.
resource "google_project_service" "required" {
  for_each = local.services

  service = each.value
  # Switching a service off can delete what it manages, so destroy leaves them on.
  disable_on_destroy = false
  depends_on         = [module.project]
}
