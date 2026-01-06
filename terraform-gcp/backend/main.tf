resource "google_storage_bucket" "tf_state" {
  name          = var.bucket_name
  project       = var.project_id
  location      = var.location
  storage_class = "STANDARD"
  force_destroy = false
  versioning {
    enabled = true
  }
  uniform_bucket_level_access = true
  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = 365
    }
  }
  labels = {
    purpose = "terraform-state"
  }
}

output "state_bucket_name" {
  value       = google_storage_bucket.tf_state.name
  description = "Name of the GCS bucket holding remote Terraform state"
}
