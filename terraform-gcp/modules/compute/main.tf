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
  zone    = var.zone
}

locals {
  instances = [
    {
      name           = "control-plane"
      machine_type   = var.machine_type_control
      disk_size      = var.boot_disk_gb
      tags           = ["ssh-enabled"]
      labels         = { role = "control", cluster = "baseline" }
      startup_script = file("${path.module}/scripts/control-plane.sh")
    },
    {
      name           = "app-worker-1"
      machine_type   = var.machine_type_app
      disk_size      = var.boot_disk_gb
      tags           = ["ssh-enabled", "app-nodes"]
      labels         = { role = "app1", tier = "app", cluster = "baseline" }
      startup_script = file("${path.module}/scripts/worker.sh")
    },
    {
      name           = "app-worker-2"
      machine_type   = var.machine_type_app
      disk_size      = var.boot_disk_gb
      tags           = ["ssh-enabled", "app-nodes"]
      labels         = { role = "app2", tier = "app", cluster = "baseline" }
      startup_script = file("${path.module}/scripts/worker.sh")
    },
    {
      name           = "data-worker"
      machine_type   = var.machine_type_data
      disk_size      = var.data_disk_gb
      tags           = ["ssh-enabled"]
      labels         = { role = "data", cluster = "baseline" }
      startup_script = file("${path.module}/scripts/worker.sh")
    },
    {
      name           = "loadgen"
      machine_type   = var.machine_type_loadgen
      disk_size      = var.boot_disk_gb
      tags           = ["ssh-enabled", "iap-ssh-enabled"]
      labels         = { role = "loadgen" }
      startup_script = file("${path.module}/scripts/loadgen.sh")
    }
  ]
}

resource "google_compute_instance" "vms" {
  for_each                      = { for inst in local.instances : inst.name => inst }
  name                          = each.key
  machine_type                  = each.value.machine_type
  zone                          = var.zone
  allow_stopping_for_update     = true

  boot_disk {
    initialize_params {
      image = "projects/debian-cloud/global/images/family/debian-12" # Debian 12
      size  = each.value.disk_size
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = var.subnet_self_link
    # Assign external IP to all VMs except loadgen
    dynamic "access_config" {
      for_each = each.key != "loadgen" ? [1] : []
      content {}
    }
  }

  # Use custom service account for all machines
  service_account {
    email  = var.k8s_worker_service_account_email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  tags   = each.value.tags
  labels = each.value.labels

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = each.value.startup_script
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  lifecycle {
    prevent_destroy = true
  }
}
