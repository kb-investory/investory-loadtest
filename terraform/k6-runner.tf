# Runs k6 (and provision.mjs, which needs Node) from inside the same VPC so
# the load test's network path doesn't include the tester's home internet —
# k6 hits the app VMs' internal IPs directly. Also runs the observability
# stack (Grafana/InfluxDB, docker compose) so it needs Docker too.

resource "google_compute_instance" "k6_runner" {
  name         = "loadtest-k6-runner"
  machine_type = var.k6_machine_type
  zone         = var.zone_app

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 20
    }
  }

  network_interface {
    subnetwork = data.google_compute_subnetwork.default.id
  }

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = <<-EOT
      #!/bin/bash
      set -euo pipefail

      ${local.docker_startup_script}

      # k6
      apt-get install -y gnupg curl
      curl -fsSL https://dl.k6.io/key.gpg | gpg --dearmor -o /usr/share/keyrings/k6-archive-keyring.gpg
      echo "deb [signed-by=/usr/share/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main" \
        > /etc/apt/sources.list.d/k6.list
      apt-get update
      apt-get install -y k6

      # Node (for provision.mjs)
      curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
      apt-get install -y nodejs

      # MySQL client (for schema checks / manual queries during the test)
      apt-get install -y default-mysql-client
    EOT
  }
}
