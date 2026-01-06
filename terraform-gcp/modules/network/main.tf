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
  region  = var.region
}

resource "google_compute_network" "vpc" {
  name                    = "main-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name          = "main-subnet"
  ip_cidr_range = var.subnet_cidr
  region        = var.region
  network       = google_compute_network.vpc.id
}

# Allow internal traffic within VPC CIDR
resource "google_compute_firewall" "internal" {
  name    = "allow-internal"
  network = google_compute_network.vpc.name
  allow {
    protocol = "tcp"
  }
  allow {
    protocol = "udp"
  }
  allow {
    protocol = "icmp"
  }
  source_ranges = [var.vpc_cidr]
}

# Allow SSH from maintainer IP
resource "google_compute_firewall" "ssh" {
  name    = "allow-ssh"
  network = google_compute_network.vpc.name
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
  source_ranges = [var.ssh_source_ip]
  target_tags   = ["ssh-enabled"]
}

# Allow IAP (Identity-Aware Proxy) for SSH tunneling to instances without external IPs
resource "google_compute_firewall" "iap_ssh" {
  name    = "allow-iap-ssh"
  network = google_compute_network.vpc.name
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
  # IAP's IP range for TCP forwarding
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["iap-ssh-enabled"]
}

# Allow NodePort range only from within subnet (broader than single loadgen IP)
resource "google_compute_firewall" "nodeport" {
  name    = "allow-nodeport"
  network = google_compute_network.vpc.name
  allow {
    protocol = "tcp"
    ports    = ["30000-32767"]
  }
  source_ranges = [var.subnet_cidr]
  target_tags   = ["app-nodes"]
}
