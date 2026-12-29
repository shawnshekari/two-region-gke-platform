# Checks the platform stack without Google Cloud. The providers are simulated, so nothing is
# created and no account is needed. Run it with: terraform test

mock_provider "google" {
  mock_data "google_project" {
    defaults = { number = "123456789012" }
  }
  mock_resource "google_compute_global_address" {
    defaults = { address = "203.0.113.10" }
  }
}

variables {
  project_id           = "test-project"
  attestor             = "projects/test-project/attestors/built-by-ci-cd"
  notification_channel = "projects/test-project/notificationChannels/1"
  admin_networks       = { office = "203.0.113.7/32" }
}

run "nothing_is_open_to_the_internet" {
  command = plan

  assert {
    condition     = alltrue([for cluster in google_container_cluster.apps : cluster.private_cluster_config[0].enable_private_nodes])
    error_message = "The nodes must not have public addresses."
  }
  assert {
    condition = alltrue([
      for cluster in google_container_cluster.apps :
      [for block in cluster.master_authorized_networks_config[0].cidr_blocks : block.cidr_block] == ["203.0.113.7/32"]
    ])
    error_message = "Only the addresses in admin_networks may reach the control planes."
  }
  assert {
    condition     = google_sql_database_instance.primary.settings[0].ip_configuration[0].ipv4_enabled == false
    error_message = "The database must not have a public address."
  }
  assert {
    condition = alltrue([
      for rule in [google_compute_firewall.load_balancer_to_pods] :
      !contains(rule.source_ranges, "0.0.0.0/0")
    ])
    error_message = "Only the load balancer may reach the pods from outside."
  }
}

run "subnets_do_not_overlap" {
  command = plan

  assert {
    # An address range that starts inside another one would give the same start after masking.
    condition = alltrue(flatten([
      for region, subnets in local.subnets : [
        for pair in setproduct(keys(subnets), keys(subnets)) :
        pair[0] == pair[1] || (
          tonumber(split("/", subnets[pair[0]])[1]) > tonumber(split("/", subnets[pair[1]])[1]) ||
          cidrhost("${cidrhost(subnets[pair[1]], 0)}/${split("/", subnets[pair[0]])[1]}", 0) != cidrhost(subnets[pair[0]], 0)
        )
      ]
    ]))
    error_message = "Two subnets of a region overlap."
  }
  assert {
    condition     = local.subnets["us-east1"].pods == "10.20.128.0/17" && local.subnets["us-east1"].nodes == "10.20.4.0/22"
    error_message = "The subnets are not divided as the comments in network.tf say."
  }
}

# The security scanner cannot see these settings, because a loop adds them.
run "the_loops_add_what_the_scanner_cannot_see" {
  command = plan

  variables {
    database_replica = true
  }

  assert {
    condition = alltrue([
      for instance in concat([google_sql_database_instance.primary], values(google_sql_database_instance.replica)) :
      length(setsubtract(
        ["log_checkpoints=on", "log_connections=on", "log_disconnections=on", "log_lock_waits=on", "log_statement=ddl"],
        [for flag in instance.settings[0].database_flags : "${flag.name}=${flag.value}"]
      )) == 0
    ])
    error_message = "Both databases must record connections, waits and structure changes."
  }
  assert {
    condition = anytrue([
      for rule in google_compute_security_policy.public.rule :
      rule.action == "deny(403)" && strcontains(try(rule.match[0].expr[0].expression, ""), "cve-canary")
    ])
    error_message = "Cloud Armor must block the Log4j attack."
  }
  assert {
    condition = alltrue([
      for pool in google_container_node_pool.pool :
      pool.node_config[0].workload_metadata_config[0].mode == "GKE_METADATA"
    ])
    error_message = "Pods must not be able to use the identity of their node."
  }
}

run "only_signed_images_may_run" {
  command = plan

  assert {
    condition = (
      google_binary_authorization_policy.signed_images_only.default_admission_rule[0].evaluation_mode == "REQUIRE_ATTESTATION" &&
      google_binary_authorization_policy.signed_images_only.default_admission_rule[0].enforcement_mode == "ENFORCED_BLOCK_AND_AUDIT_LOG"
    )
    error_message = "Unsigned images must be refused, and not only reported."
  }
  assert {
    condition     = alltrue([for cluster in google_container_cluster.apps : cluster.binary_authorization[0].evaluation_mode == "PROJECT_SINGLETON_POLICY_ENFORCE"])
    error_message = "Every cluster must follow the image policy."
  }
}

run "secrets_have_only_the_readers_they_need" {
  command = plan

  assert {
    condition     = local.secrets["events-api-migration-password"] == ["events-api-migrations"]
    error_message = "Only the schema job may read the password that can change the tables."
  }
  assert {
    condition     = length(local.secrets["test-transaction-key"]) == 0
    error_message = "No application may read the key that marks test transactions."
  }
  assert {
    condition     = !anytrue([for grant in values(local.secret_readers) : grant.reader == "quotes-api"])
    error_message = "quotes-api needs no secret."
  }
}

run "the_test_deployment_is_the_small_one" {
  command = plan

  assert {
    condition = (
      google_sql_database_instance.primary.settings[0].availability_type == "ZONAL" &&
      length(google_sql_database_instance.replica) == 0 &&
      length(google_monitoring_alert_policy.replica_delay) == 0
    )
    error_message = "The standby and the replica must be off by default."
  }
  assert {
    condition     = google_container_cluster.apps["us-central1"].location == "us-central1-a"
    error_message = "Test clusters must use one zone."
  }
  assert {
    condition     = google_sql_database_instance.primary.deletion_protection
    error_message = "Protection from deletion must be on unless somebody switches it off."
  }
}

run "the_production_options_work" {
  command = plan

  variables {
    regional_clusters = true
    system_node_pool  = true
    database_standby  = true
    database_replica  = true
    domain_name       = "api.example.com"
  }

  assert {
    condition = (
      google_sql_database_instance.primary.settings[0].availability_type == "REGIONAL" &&
      keys(google_sql_database_instance.replica) == ["us-east1"] &&
      length(google_monitoring_alert_policy.replica_delay) == 1
    )
    error_message = "The standby, the replica in the second region and its alert must exist."
  }
  assert {
    condition     = google_container_cluster.apps["us-east1"].location == "us-east1" && length(google_container_node_pool.pool) == 4
    error_message = "Clusters must be regional, and each needs a second node pool."
  }
  assert {
    condition = (
      length(google_compute_managed_ssl_certificate.public) == 1 &&
      length(google_compute_ssl_certificate.self_signed) == 0 &&
      output.public_url == "https://api.example.com"
    )
    error_message = "A domain name must replace the self-signed certificate."
  }
}

run "a_third_region_is_only_a_setting" {
  command = plan

  variables {
    database_replica = true
    regions = {
      us-central1 = { role = "primary", zones = ["us-central1-a"], ip_range = "10.10.0.0/16", maintenance_days = ["WE", "TH", "FR"] }
      us-east1    = { role = "secondary", zones = ["us-east1-b"], ip_range = "10.20.0.0/16", maintenance_days = ["SU", "MO", "TU"] }
      us-west1    = { role = "secondary", zones = ["us-west1-a"], ip_range = "10.30.0.0/16", maintenance_days = ["SU", "MO", "TU"] }
    }
  }

  assert {
    condition     = length(google_container_cluster.apps) == 3 && length(google_sql_database_instance.replica) == 2
    error_message = "A third region must add a cluster and a replica."
  }
}

run "wrong_settings_are_refused" {
  command = plan

  variables {
    project_id                = "Not A Project"
    attestor                  = "built-by-ci-cd"
    notification_channel      = "me@example.com"
    google_services_ip_range  = "192.0.2.0/24"
    admin_networks            = { everyone = "0.0.0.0/0" }
    node_machine_type         = "big"
    nodes_per_cluster         = { minimum = 5, maximum = 2 }
    database_tier             = "db-f1-micro"
    database_edition          = "CHEAP"
    backup_location           = "The Moon"
    requests_per_minute_limit = 0
    domain_name               = "https://example.com/"
  }

  expect_failures = [
    var.project_id, var.attestor, var.notification_channel, var.google_services_ip_range,
    var.admin_networks, var.node_machine_type, var.nodes_per_cluster, var.database_tier,
    var.database_edition, var.backup_location, var.requests_per_minute_limit, var.domain_name,
  ]
}

run "wrong_regions_are_refused" {
  command = plan

  variables {
    # Two primaries, a zone of another region, a range that is used twice, and too few days.
    regions = {
      us-central1 = { role = "primary", zones = ["us-east1-b"], ip_range = "10.10.0.0/16", maintenance_days = ["WE"] }
      us-east1    = { role = "primary", zones = ["us-east1-b"], ip_range = "10.10.0.0/16", maintenance_days = ["SU", "MO", "TU"] }
    }
  }

  expect_failures = [var.regions]
}
