# The service targets, the error budget, and the alerts that say how fast it is being used.
# They measure what customers see, at the load balancer.

# Where all alerts and budget warnings go. The platform stack uses the same channel.
resource "google_monitoring_notification_channel" "email" {
  display_name = "Alerts by email"
  type         = "email"
  labels       = { email_address = var.alert_email }
  depends_on   = [google_project_service.required]
}

# Groups the targets below under one name in Cloud Monitoring. It covers both applications, because
# customers see one address.
resource "google_monitoring_custom_service" "public_api" {
  service_id   = "public-api"
  display_name = "Public API"
  depends_on   = [google_project_service.required]
}

# A server error counts against the budget. An answer such as "unknown ticker" (404) does not,
# because it is the caller's mistake.
resource "google_monitoring_slo" "availability" {
  service             = google_monitoring_custom_service.public_api.service_id
  slo_id              = "availability"
  display_name        = "Requests without a server error"
  goal                = var.availability_target
  rolling_period_days = 30

  request_based_sli {
    good_total_ratio {
      total_service_filter = join(" AND ", [
        "resource.type=\"https_lb_rule\"",
        "metric.type=\"loadbalancing.googleapis.com/https/request_count\"",
      ])
      bad_service_filter = join(" AND ", [
        "resource.type=\"https_lb_rule\"",
        "metric.type=\"loadbalancing.googleapis.com/https/request_count\"",
        "metric.labels.response_code_class=500",
      ])
    }
  }
}

# This measures from the load balancer to our services and back. The time that an answer spends on
# the internet is left out, because it depends on where the caller is and we cannot change it.
resource "google_monitoring_slo" "latency" {
  service             = google_monitoring_custom_service.public_api.service_id
  slo_id              = "latency"
  display_name        = "Requests answered within ${var.latency_limit_ms} ms"
  goal                = var.latency_target
  rolling_period_days = 30

  request_based_sli {
    distribution_cut {
      distribution_filter = join(" AND ", [
        "resource.type=\"https_lb_rule\"",
        "metric.type=\"loadbalancing.googleapis.com/https/backend_latencies\"",
      ])
      range {
        min = 0
        max = var.latency_limit_ms
      }
    }
  }
}

# How fast the error budget may be used before somebody is told.
locals {
  # A burn rate of 1 uses up exactly the whole budget in 30 days. Each alert looks at a long
  # period, to ignore short spikes, and at a short one, to clear soon after the problem ends.
  burn_alerts = {
    fast = {
      rate   = 14.4, long_period = "3600s", short_period = "300s", severity = "CRITICAL"
      advice = "2% of the monthly error budget was used in one hour. Act now. If there was a release, run scripts/rollback.sh."
    }
    slow = {
      rate   = 6, long_period = "21600s", short_period = "1800s", severity = "WARNING"
      advice = "5% of the monthly error budget was used in six hours. Find the cause today."
    }
  }
}

# Two alerts, fast and slow. Each one fires only when both of its periods are above the limit.
resource "google_monitoring_alert_policy" "error_budget" {
  for_each = local.burn_alerts

  display_name = "Error budget: ${each.key} burn"
  combiner     = "AND"
  severity     = each.value.severity

  dynamic "conditions" {
    for_each = [each.value.long_period, each.value.short_period]
    content {
      display_name = "Burn rate above ${each.value.rate} over ${conditions.value}"
      condition_threshold {
        filter          = "select_slo_burn_rate(\"${google_monitoring_slo.availability.name}\", \"${conditions.value}\")"
        comparison      = "COMPARISON_GT"
        threshold_value = each.value.rate
        duration        = "0s"
      }
    }
  }

  documentation {
    content   = each.value.advice
    mime_type = "text/markdown"
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
}
