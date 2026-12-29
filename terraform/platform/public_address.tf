# What the internet sees: one address, its certificate, and the firewall in front of it.

# The fixed address of the load balancer. It is created here and not by Kubernetes, because the
# certificate has to contain it.
resource "google_compute_global_address" "public" {
  name = "public-gateway"
}

# Without a domain name, no public authority can confirm who we are. We therefore sign the
# certificate ourselves, and our own scripts are told to trust exactly this one.
ephemeral "tls_private_key" "public" {
  count = var.domain_name == null ? 1 : 0

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

# Keeps the certificate's private key in Secret Manager, for the same reason as our passwords: it
# must not appear in Terraform's state file.
resource "google_secret_manager_secret" "certificate_key" {
  count = var.domain_name == null ? 1 : 0

  secret_id = "public-certificate-key"
  replication {
    auto {}
  }
}

# The key itself, inside that entry.
resource "google_secret_manager_secret_version" "certificate_key" {
  count = var.domain_name == null ? 1 : 0

  secret                 = google_secret_manager_secret.certificate_key[0].id
  secret_data_wo         = ephemeral.tls_private_key.public[0].private_key_pem
  secret_data_wo_version = 1
}

# Reading the key back guarantees that the certificate and the load balancer use the same one.
ephemeral "google_secret_manager_secret_version" "certificate_key" {
  count = var.domain_name == null ? 1 : 0

  secret  = google_secret_manager_secret.certificate_key[0].id
  version = google_secret_manager_secret_version.certificate_key[0].version
}

# The certificate. It is valid for 30 days, which is longer than any session.
resource "tls_self_signed_cert" "public" {
  count = var.domain_name == null ? 1 : 0

  private_key_pem_wo         = ephemeral.google_secret_manager_secret_version.certificate_key[0].secret_data
  private_key_pem_wo_version = google_secret_manager_secret_version.certificate_key[0].version
  ip_addresses               = [google_compute_global_address.public.address]
  validity_period_hours      = 30 * 24
  allowed_uses               = ["digital_signature", "server_auth"]
  subject {
    common_name = "Test deployment"
  }
}

# Uploads the certificate and its key, so that the load balancer can use them.
resource "google_compute_ssl_certificate" "self_signed" {
  count = var.domain_name == null ? 1 : 0

  name                   = "public-self-signed"
  certificate            = tls_self_signed_cert.public[0].cert_pem
  private_key_wo         = ephemeral.google_secret_manager_secret_version.certificate_key[0].secret_data
  private_key_wo_version = google_secret_manager_secret_version.certificate_key[0].version
}

# With a domain name, Google issues and renews a certificate that every browser trusts.
resource "google_dns_managed_zone" "public" {
  count = var.domain_name == null ? 0 : 1

  name        = "public"
  dns_name    = "${var.domain_name}."
  description = "Public name of the applications"
  dnssec_config {
    state = "on"
  }
}

# Points the name at our address.
resource "google_dns_record_set" "public" {
  count = var.domain_name == null ? 0 : 1

  managed_zone = google_dns_managed_zone.public[0].name
  name         = google_dns_managed_zone.public[0].dns_name
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_global_address.public.address]
}

# Google issues this certificate only after the name points at our address, which can take an hour.
resource "google_compute_managed_ssl_certificate" "public" {
  count = var.domain_name == null ? 0 : 1

  name = "public-managed"
  managed {
    domains = [var.domain_name]
  }
}

# Refuses old versions of TLS, the encryption behind HTTPS, because they can be broken.
resource "google_compute_ssl_policy" "public" {
  name            = "public-gateway"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
}

# Which known attacks are blocked. If a normal request gets a 403, the load balancer's log names the
# rule that blocked it.
locals {
  # Google maintains these rule sets. Sensitivity 1 has the fewest false alarms.
  attack_rules = {
    sql-injection        = { priority = 1000, rule_set = "sqli-v33-stable" }
    cross-site-scripting = { priority = 1010, rule_set = "xss-v33-stable" }
    file-access          = { priority = 1020, rule_set = "lfi-v33-stable" }
    remote-file          = { priority = 1030, rule_set = "rfi-v33-stable" }
    remote-command       = { priority = 1040, rule_set = "rce-v33-stable" }
    scanners             = { priority = 1050, rule_set = "scannerdetection-v33-stable" }
    protocol-attack      = { priority = 1060, rule_set = "protocolattack-v33-stable" }
    known-exploits       = { priority = 1070, rule_set = "cve-canary" }
  }
}

# Cloud Armor checks every request before it reaches a cluster.
resource "google_compute_security_policy" "public" {
  #checkov:skip=CKV_GCP_73:The rule known-exploits covers it. The scanner cannot see rules in a loop.
  name        = "public-gateway"
  description = "Blocks known attacks and limits how fast one address can send requests"
  type        = "CLOUD_ARMOR"

  advanced_options_config {
    # Looks inside JSON fields, instead of treating the whole body as one text.
    json_parsing = "STANDARD"
    log_level    = "NORMAL"
  }

  dynamic "rule" {
    for_each = local.attack_rules
    content {
      action      = "deny(403)"
      priority    = rule.value.priority
      description = rule.key
      match {
        expr {
          expression = "evaluatePreconfiguredWaf('${rule.value.rule_set}', {'sensitivity': 1})"
        }
      }
    }
  }

  # Protects against one caller who sends far too much. Requests above the limit get a 429.
  rule {
    action      = "throttle"
    priority    = 2000
    description = "rate-limit"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = var.requests_per_minute_limit
        interval_sec = 60
      }
    }
  }

  # Google requires a last rule. The rate limit above already matches every request.
  rule {
    action      = "allow"
    priority    = 2147483647
    description = "default"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }
}
