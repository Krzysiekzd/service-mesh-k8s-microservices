output "iam_enabled" { value = true }

output "k8s_worker_service_account_email" {
  description = "Email of the service account for Kubernetes worker nodes"
  value       = google_service_account.k8s_worker.email
}
