variable "project_id" { type = string }
variable "region" { type = string }
variable "zone" { type = string }
variable "vpc_cidr" { type = string }
variable "subnet_cidr" { type = string }
variable "machine_type_control" { type = string }
variable "machine_type_app" { type = string }
variable "machine_type_data" { type = string }
variable "machine_type_loadgen" { type = string }
variable "boot_disk_gb" { type = number }
variable "data_disk_gb" { type = number }
variable "artifact_repo_name" { type = string }
variable "artifact_repo_format" { type = string }
variable "ssh_source_ip" { type = string }

variable "billing_account" {
  type    = string
  default = null
}

variable "budget_amount" {
  type    = number
  default = null
}

# New: image tag used for container builds (optional convenience)
variable "image_tag" {
  type    = string
  default = "v1"
}
