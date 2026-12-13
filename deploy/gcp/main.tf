# Provisiona UMA VM "Always Free" (e2-micro) no Google Cloud para o teste da
# mini-CDN. A segunda instância do servidor roda na sua própria máquina (local),
# então basta 1 VM na nuvem: o cliente mede o RTT para o servidor local (~ms) e
# para o da nuvem (dezenas de ms) e escolhe o mais próximo.
#
# Cria uma VPC dedicada, firewall (SSH + porta UDP do Sigma + dashboard) e a VM.
# O binário é enviado depois por deploy.sh. Compatível com OpenTofu e Terraform.
#
# Autenticação: Application Default Credentials
#   gcloud auth application-default login

terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0.0"
    }
  }
}

provider "google" {
  project = var.project
  region  = var.region
  zone    = var.zone
}

resource "google_compute_network" "vpc" {
  name                    = "sigma-net"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name          = "sigma-subnet"
  ip_cidr_range = "10.10.0.0/24"
  region        = var.region
  network       = google_compute_network.vpc.id
}

resource "google_compute_firewall" "allow" {
  name    = "sigma-allow"
  network = google_compute_network.vpc.id

  allow {
    protocol = "tcp"
    ports    = ["22", tostring(var.dashboard_port)]
  }
  allow {
    protocol = "udp"
    ports    = [tostring(var.udp_port)]
  }

  source_ranges = [var.client_cidr]
}

resource "google_compute_instance" "server" {
  name         = "sigma-server"
  machine_type = var.machine_type # e2-micro = Always Free (us-west1/us-central1/us-east1)
  zone         = var.zone

  boot_disk {
    initialize_params {
      image = var.image
      size  = 30            # até 30 GB de Standard PD cabem no Always Free
      type  = "pd-standard" # disco padrão (free tier); pd-balanced/ssd são cobrados
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.subnet.id
    access_config {} # IP público efêmero
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${trimspace(file(pathexpand(var.ssh_public_key)))}"
  }
}
