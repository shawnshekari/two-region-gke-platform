output "image_repository" {
  description = "Address to push images to, followed by the application name and version."
  value       = "${google_artifact_registry_repository.images.location}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.name}"
}

output "logs_dataset" {
  description = "BigQuery dataset that receives the exported logs."
  value       = "${var.project_id}.${google_bigquery_dataset.logs.dataset_id}"
}

output "role_accounts" {
  description = "Test account of each role."
  value       = { for role, account in google_service_account.role : role => account.email }
}

output "attestor" {
  description = "Attestor that GKE will require. Used by the platform stack."
  value       = google_binary_authorization_attestor.image_signer.id
}

output "image_signing_key_version" {
  description = "Key version that CI/CD signs images with."
  value       = data.google_kms_crypto_key_version.image_signer.id
}

output "notification_channel" {
  description = "Channel for alerts. Used by the platform stack."
  value       = google_monitoring_notification_channel.email.id
}
