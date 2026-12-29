# Sends warnings about spending. A budget never stops anything, so docs/PLAN.md also has rules
# for how long a session may last.
resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account
  display_name    = "${var.project_id} monthly budget"

  budget_filter {
    projects = ["projects/${data.google_project.current.number}"]
    # Count the real price, even while free credits are paying for it.
    credit_types_treatment = "EXCLUDE_ALL_CREDITS"
  }
  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(var.monthly_budget_usd)
    }
  }

  # The first is at 20%, because one forgotten cluster reaches that within a day.
  dynamic "threshold_rules" {
    for_each = [0.2, 0.6, 1.0]
    content {
      threshold_percent = threshold_rules.value
    }
  }

  all_updates_rule {
    monitoring_notification_channels = [google_monitoring_notification_channel.email.id]
  }
}
