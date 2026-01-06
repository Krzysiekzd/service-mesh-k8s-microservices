terraform {
  required_version = ">= 1.12.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

module "compute" {
  source                            = "../../modules/compute"
  project_id                        = var.project_id
  zone                              = var.zone
  subnet_self_link                  = module.network.subnet_self_link
  machine_type_control              = var.machine_type_control
  machine_type_app                  = var.machine_type_app
  machine_type_data                 = var.machine_type_data
  machine_type_loadgen              = var.machine_type_loadgen
  boot_disk_gb                      = var.boot_disk_gb
  data_disk_gb                      = var.data_disk_gb
  k8s_worker_service_account_email  = module.iam.k8s_worker_service_account_email
}

module "network" {
  source       = "../../modules/network"
  project_id   = var.project_id
  region       = var.region
  vpc_cidr     = var.vpc_cidr
  subnet_cidr  = var.subnet_cidr
  ssh_source_ip = var.ssh_source_ip
}

module "artifact" {
  source     = "../../modules/artifact-registry"
  project_id = var.project_id
  region     = var.region
  repo_name  = var.artifact_repo_name
  format     = var.artifact_repo_format
}

module "iam" {
  source     = "../../modules/iam"
  project_id = var.project_id
}

module "budget" {
  source          = "../../modules/budget"
  project_id      = var.project_id
  billing_account = var.billing_account
  amount          = var.budget_amount
  count           = var.billing_account != null && var.budget_amount != null ? 1 : 0
}
