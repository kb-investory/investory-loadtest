# Reuse the existing "default" VPC/subnet — no need for a dedicated network,
# these VMs just need to reach each other and Cloud SQL's public IP (via the
# existing Cloud NAT already covering this region for outbound).
data "google_compute_network" "default" {
  name = "default"
}

data "google_compute_subnetwork" "default" {
  name   = "default"
  region = var.region
}
