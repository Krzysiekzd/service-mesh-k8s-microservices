terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
}

# Service account for Kubernetes worker nodes
resource "google_service_account" "k8s_worker" {
  account_id   = "k8s-worker-nodes"
  display_name = "Kubernetes Worker Nodes Service Account"
  description  = "Service account for Kubernetes worker nodes with Artifact Registry access"
}

# Grant Artifact Registry Reader permission to pull container images
resource "google_project_iam_member" "k8s_worker_artifact_registry" {
  project = var.project_id
  role    = "roles/artifactregistry.reader"
  member  = "serviceAccount:${google_service_account.k8s_worker.email}"
}

# Grant basic compute permissions (optional, for node functionality)
resource "google_project_iam_member" "k8s_worker_monitoring_metric_writer" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.k8s_worker.email}"
}

resource "google_project_iam_member" "k8s_worker_logging_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.k8s_worker.email}"
}
