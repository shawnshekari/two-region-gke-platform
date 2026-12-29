# The one database that all pods in all clusters share.

# Settings of PostgreSQL itself. Both the primary and the replica use them.
locals {
  database_flags = {
    # Records who connects, what waits, what is slow, and every change to the structure.
    log_checkpoints            = "on"
    log_connections            = "on"
    log_disconnections         = "on"
    log_lock_waits             = "on"
    log_min_duration_statement = "500"
    log_statement              = "ddl"
    # Two clusters with two release slots of four pods can open 48 connections.
    max_connections = "100"
  }
}

# A random ending for the name of the server. Google does not allow the name of a deleted one to be
# used again for a week, so a fixed name would block the next session.
resource "random_id" "database" {
  byte_length = 3
}

# The database server. database_standby adds a second machine in another zone that takes over within
# minutes. The scanner notes below are reasons for skipping a check: it cannot see settings that a
# loop adds, so tests/platform.tftest.hcl checks those instead.
resource "google_sql_database_instance" "primary" {
  #checkov:skip=CKV_GCP_51:Set in database_flags.
  #checkov:skip=CKV_GCP_52:Set in database_flags.
  #checkov:skip=CKV_GCP_53:Set in database_flags.
  #checkov:skip=CKV_GCP_54:Set in database_flags.
  #checkov:skip=CKV_GCP_145:Set in database_flags.
  #checkov:skip=CKV_GCP_109:The default of PostgreSQL already records every failed statement.
  #checkov:skip=CKV_GCP_137:The default of PostgreSQL is already the value that this asks for.
  #checkov:skip=CKV_GCP_108:Only pods connect, and they have no host names.
  #checkov:skip=CKV_GCP_110:Connections and structure changes are recorded without this extension.
  #checkov:skip=CKV_GCP_111:Full statements would copy the content of events into the logs.
  #checkov:skip=CKV2_GCP_13:Only slow statements are recorded, to limit the amount of logs.
  #checkov:skip=CKV_GCP_79:We chose version 17 to match the local test database.
  name             = "events-${random_id.database.hex}"
  database_version = "POSTGRES_17"
  region           = local.primary_region
  # This setting stops Terraform, and the one further down stops everyone else.
  deletion_protection = var.protect_from_deletion

  settings {
    tier                        = var.database_tier
    edition                     = var.database_edition
    availability_type           = var.database_standby ? "REGIONAL" : "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = 10
    disk_autoresize             = true
    deletion_protection_enabled = var.protect_from_deletion
    # The same zone as the primary cluster, so that queries have a short way.
    location_preference {
      zone = var.regions[local.primary_region].zones[0]
    }

    # Reachable only from our own network, and only with encryption.
    ip_configuration {
      ipv4_enabled    = false
      private_network = google_compute_network.platform.id
      ssl_mode        = "ENCRYPTED_ONLY"
    }
    # A daily backup, plus a log of every change. Together they can restore any moment of the last
    # seven days, which protects against mistakes that a standby would copy at once.
    backup_configuration {
      enabled                        = true
      location                       = var.backup_location
      start_time                     = "09:00"
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7
      backup_retention_settings {
        retained_backups = 7
      }
    }
    # Shows which queries are slow, in the Cloud SQL console.
    insights_config {
      query_insights_enabled = true
    }
    dynamic "database_flags" {
      for_each = local.database_flags
      content {
        name  = database_flags.key
        value = database_flags.value
      }
    }
  }
  depends_on = [google_service_networking_connection.google_services]
}

# A copy in the other region. If the primary region is lost, a person promotes it.
resource "google_sql_database_instance" "replica" {
  #checkov:skip=CKV_GCP_51:Set in database_flags.
  #checkov:skip=CKV_GCP_52:Set in database_flags.
  #checkov:skip=CKV_GCP_53:Set in database_flags.
  #checkov:skip=CKV_GCP_54:Set in database_flags.
  #checkov:skip=CKV_GCP_145:Set in database_flags.
  #checkov:skip=CKV_GCP_109:See the primary database.
  #checkov:skip=CKV_GCP_137:See the primary database.
  #checkov:skip=CKV_GCP_108:See the primary database.
  #checkov:skip=CKV_GCP_110:See the primary database.
  #checkov:skip=CKV_GCP_111:See the primary database.
  #checkov:skip=CKV2_GCP_13:See the primary database.
  #checkov:skip=CKV_GCP_79:A replica must have the same version as the primary database.
  for_each = var.database_replica ? local.secondary_regions : toset([])

  name                 = "${google_sql_database_instance.primary.name}-${each.key}"
  master_instance_name = google_sql_database_instance.primary.name
  database_version     = google_sql_database_instance.primary.database_version
  region               = each.key
  deletion_protection  = var.protect_from_deletion

  settings {
    tier                        = var.database_tier
    edition                     = var.database_edition
    availability_type           = "ZONAL"
    disk_type                   = "PD_SSD"
    disk_autoresize             = true
    deletion_protection_enabled = var.protect_from_deletion

    # The same protection as the primary, because it holds the same data.
    ip_configuration {
      ipv4_enabled    = false
      private_network = google_compute_network.platform.id
      ssl_mode        = "ENCRYPTED_ONLY"
    }
    dynamic "database_flags" {
      for_each = local.database_flags
      content {
        name  = database_flags.key
        value = database_flags.value
      }
    }
  }
}

# The database inside the server. The schema job creates the tables in it.
resource "google_sql_database" "events" {
  name     = "events"
  instance = google_sql_database_instance.primary.name
  # Tables would block the deletion. They disappear together with the instance.
  deletion_policy = "ABANDON"
}

# Reading the password back from Secret Manager guarantees that both places hold the same one,
# even if an earlier attempt stopped halfway.
ephemeral "google_secret_manager_secret_version" "migration_password" {
  secret  = google_secret_manager_secret.secret["events-api-migration-password"].id
  version = google_secret_manager_secret_version.secret["events-api-migration-password"].version
}

# Used only by the schema job, which then creates the more limited account of the application.
resource "google_sql_user" "migrations" {
  name                = "events_migrations"
  instance            = google_sql_database_instance.primary.name
  password_wo         = ephemeral.google_secret_manager_secret_version.migration_password.secret_data
  password_wo_version = google_secret_manager_secret_version.secret["events-api-migration-password"].version
  deletion_policy     = "ABANDON"
}
