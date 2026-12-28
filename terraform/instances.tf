# App VMs. No external IP (IAP-only access, same pattern already proven out
# on the production API VMs) and enable-oslogin baked in from birth — no
# need to repeat the enable-oslogin-breaks-existing-ssh dance since these are
# brand new instances with no prior SSH setup to break.

locals {
  docker_startup_script = <<-EOT
    #!/bin/bash
    set -euo pipefail
    apt-get update
    apt-get install -y ca-certificates curl gnupg
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/debian/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list
    apt-get update
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
    systemctl enable --now docker
  EOT
}

resource "google_compute_instance" "loadtest_main_api" {
  name         = "loadtest-api-main-server"
  machine_type = var.main_machine_type
  zone         = var.zone_app

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = var.boot_disk_size_gb
    }
  }

  network_interface {
    subnetwork = data.google_compute_subnetwork.default.id
    # no access_config block -> no external IP
  }

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = local.docker_startup_script
  }
}

resource "google_compute_instance" "loadtest_sim_api" {
  name         = "loadtest-api-simulation-server"
  machine_type = var.sim_machine_type
  zone         = var.zone_app

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = var.boot_disk_size_gb
    }
  }

  network_interface {
    subnetwork = data.google_compute_subnetwork.default.id
  }

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = local.docker_startup_script
  }
}

resource "google_compute_instance" "loadtest_mock_broker" {
  name         = "loadtest-mock-server"
  machine_type = var.mock_machine_type
  zone         = var.zone_mock

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = var.boot_disk_size_gb
    }
  }

  network_interface {
    subnetwork = data.google_compute_subnetwork.default.id
  }

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = local.docker_startup_script
  }
}
