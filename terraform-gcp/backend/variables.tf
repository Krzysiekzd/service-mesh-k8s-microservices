variable "project_id" {
  description = "GCP project ID where the state bucket will be created"
  type        = string
}

variable "bucket_name" {
  description = "Name of the GCS bucket to create for Terraform remote state"
  type        = string
}

variable "location" {
  description = "Location/region for the state bucket (e.g. EU, US, us-central1)"
  type        = string
  default     = "EU"
}
