# Where container images are stored, and the signature that proves they are ours.

# The store for our container images. The clusters download both applications from here.
resource "google_artifact_registry_repository" "images" {
  #checkov:skip=CKV_GCP_84:Google encrypts the images with its own keys. They hold no secrets.
  location      = var.multi_region
  repository_id = "applications"
  description   = "Images of quotes-api and events-api"
  format        = "DOCKER"

  docker_config {
    # A version can never be replaced by other content, so 1.2.3 always means the same code.
    immutable_tags = true
  }

  # Images without a version are left over from builds.
  cleanup_policies {
    id     = "delete-untagged"
    action = "DELETE"
    condition {
      tag_state  = "UNTAGGED"
      older_than = "604800s" # 7 days
    }
  }
  depends_on = [google_project_service.required]
}

# Google Cloud never deletes a key ring, so its name stays in use even after a destroy. To create
# this stack again in the same project, import the key ring and the key first.
resource "google_kms_key_ring" "signing" {
  name       = "image-signing"
  location   = var.primary_region
  depends_on = [google_project_service.required]
}

# The key that signs images. Google keeps the secret half and never hands it out, so it cannot leak
# from a laptop or a build machine.
resource "google_kms_crypto_key" "image_signer" {
  name     = "image-signer"
  key_ring = google_kms_key_ring.signing.id
  purpose  = "ASYMMETRIC_SIGN"

  version_template {
    algorithm = "EC_SIGN_P256_SHA256"
  }

  lifecycle {
    # Without this key, no image that was signed before could be deployed. To remove the whole
    # stack for good, first run "terraform state rm" for the key and the key ring.
    prevent_destroy = true
  }
}

# Reads the public half of the key. The attestor below needs it to check signatures.
data "google_kms_crypto_key_version" "image_signer" {
  crypto_key = google_kms_crypto_key.image_signer.id
}

# The label that every signature is filed under. Google requires one for each attestor.
resource "google_container_analysis_note" "image_signer" {
  name = "built-by-ci-cd"
  attestation_authority {
    hint {
      human_readable_name = "Images that were built and tested by CI/CD"
    }
  }
  depends_on = [google_project_service.required]
}

# The platform stack tells GKE to run only images that this attestor has signed.
resource "google_binary_authorization_attestor" "image_signer" {
  name = "built-by-ci-cd"
  attestation_authority_note {
    note_reference = google_container_analysis_note.image_signer.name
    public_keys {
      id = data.google_kms_crypto_key_version.image_signer.id
      pkix_public_key {
        public_key_pem      = data.google_kms_crypto_key_version.image_signer.public_key[0].pem
        signature_algorithm = data.google_kms_crypto_key_version.image_signer.public_key[0].algorithm
      }
    }
  }
  depends_on = [google_project_service.required]
}

# CI/CD may sign images. Nobody else can, so nobody else can approve an image for deployment.
resource "google_kms_crypto_key_iam_member" "image_signer" {
  for_each = { for position, holder in local.holder_names.ci-cd : holder => position }

  crypto_key_id = google_kms_crypto_key.image_signer.id
  role          = "roles/cloudkms.signerVerifier"
  member        = local.role_holders.ci-cd[each.value]
}

# Signing needs four rights in total. This one lets CI/CD look up the attestor.
resource "google_binary_authorization_attestor_iam_member" "image_signer" {
  for_each = { for position, holder in local.holder_names.ci-cd : holder => position }

  attestor = google_binary_authorization_attestor.image_signer.name
  role     = "roles/binaryauthorization.attestorsViewer"
  member   = local.role_holders.ci-cd[each.value]
}

# This one lets CI/CD file a signature under the label.
resource "google_container_analysis_note_iam_member" "image_signer" {
  for_each = { for position, holder in local.holder_names.ci-cd : holder => position }

  note   = google_container_analysis_note.image_signer.name
  role   = "roles/containeranalysis.notes.attacher"
  member = local.role_holders.ci-cd[each.value]
}

# This one lets CI/CD store the finished signature. If publish_images.sh cannot sign, check all
# four.
resource "google_project_iam_member" "attestation_writer" {
  for_each = { for position, holder in local.holder_names.ci-cd : holder => position }

  project = var.project_id
  role    = "roles/containeranalysis.occurrences.editor"
  member  = local.role_holders.ci-cd[each.value]
}
