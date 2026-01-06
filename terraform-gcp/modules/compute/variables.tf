variable "project_id" { type = string }
variable "zone" { type = string }
variable "subnet_self_link" { type = string }
variable "machine_type_control" { type = string }
variable "machine_type_app" { type = string }
variable "machine_type_data" { type = string }
variable "machine_type_loadgen" { type = string }
variable "boot_disk_gb" { type = number }
variable "data_disk_gb" { 
  description = "Disk size in GB for the data worker node"
  type = number 
}
variable "k8s_worker_service_account_email" { 
  description = "Service account email for Kubernetes worker nodes"
  type = string 
}
