# Alerts about things that only exist during a session. The two alerts on the error budget are in
# the foundation stack.

# Google requests one quote every minute from several places in the world, just as a customer would.
resource "google_monitoring_uptime_check_config" "public" {
  display_name = "Public address"
  timeout      = "10s"
  period       = "60s"

  http_check {
    path    = "/quote/SCHW"
    port    = 443
    use_ssl = true
    # Our own certificate cannot be verified by Google. One for a real domain can.
    validate_ssl = var.domain_name != null
  }
  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = coalesce(var.domain_name, google_compute_global_address.public.address)
    }
  }
}

# The service targets are measured at the load balancer, so they miss requests that never get
# there. This alert notices them.
resource "google_monitoring_alert_policy" "public_address_down" {
  display_name = "The public address does not answer"
  combiner     = "OR"
  severity     = "CRITICAL"

  conditions {
    display_name = "Tests from more than one place fail"
    condition_threshold {
      filter = join(" AND ", [
        "resource.type=\"uptime_url\"",
        "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\"",
        "metric.labels.check_id=\"${google_monitoring_uptime_check_config.public.uptime_check_id}\"",
      ])
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      duration        = "60s"
      aggregations {
        alignment_period     = "300s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.host"]
      }
      trigger {
        count = 1
      }
    }
  }
  documentation {
    content   = "Follow the runbook 'Loss of a cluster' in docs/runbooks.md."
    mime_type = "text/markdown"
  }
  notification_channels = [var.notification_channel]
}

# Whatever the replica has not received yet is lost if the primary region fails.
resource "google_monitoring_alert_policy" "replica_delay" {
  count = var.database_replica ? 1 : 0

  display_name = "The database replica is more than one minute behind"
  combiner     = "OR"
  severity     = "WARNING"

  conditions {
    display_name = "Delay above 60 seconds for 5 minutes"
    condition_threshold {
      filter = join(" AND ", [
        "resource.type=\"cloudsql_database\"",
        "metric.type=\"cloudsql.googleapis.com/database/replication/replica_lag\"",
      ])
      comparison      = "COMPARISON_GT"
      threshold_value = 60
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }
  documentation {
    content   = "Follow the runbook 'Regional database promotion' in docs/runbooks.md before promoting anything."
    mime_type = "text/markdown"
  }
  notification_channels = [var.notification_channel]
}
