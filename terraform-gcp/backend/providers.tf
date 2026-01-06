provider "google" {
  project = var.project_id
  region  = "us-central1"   # not used by GCS, kept for completeness
}

