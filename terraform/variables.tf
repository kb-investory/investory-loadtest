variable "project_id" {
  type    = string
  default = "kbinvestory"
}

variable "region" {
  type    = string
  default = "asia-northeast3"
}

# Mirrors the real service->zone placement (investory-api-main-server /
# investory-api-simulation-server are in -c, investory-mock-server in -b).
variable "zone_app" {
  type    = string
  default = "asia-northeast3-c"
}

variable "zone_mock" {
  type    = string
  default = "asia-northeast3-b"
}

variable "main_machine_type" {
  type    = string
  default = "e2-medium" # matches investory-api-main-server
}

variable "sim_machine_type" {
  type    = string
  default = "e2-medium" # matches investory-api-simulation-server
}

variable "mock_machine_type" {
  type    = string
  default = "e2-small" # matches investory-mock-server
}

variable "k6_machine_type" {
  type        = string
  default     = "e2-medium"
  description = "k6 itself needs real CPU to generate 1000 VUs worth of load"
}

variable "boot_disk_size_gb" {
  type    = number
  default = 20 # matches existing app VMs
}

# Mirrors investory-mysql-db's real settings (see `gcloud sql instances
# describe investory-mysql-db`) so DB-side capacity in the test is
# representative of production, not a guess.
variable "db_tier" {
  type    = string
  default = "db-perf-optimized-N-8"
}

variable "db_edition" {
  type    = string
  default = "ENTERPRISE_PLUS"
}

variable "db_version" {
  type    = string
  default = "MYSQL_8_4"
}

variable "db_disk_size_gb" {
  type    = number
  default = 100
}

variable "db_zone" {
  type    = string
  default = "asia-northeast3-b" # matches investory-mysql-db's locationPreference
}

variable "db_name" {
  type    = string
  default = "kbinvestory_loadtest"
}

variable "db_user" {
  type    = string
  default = "loadtest"
}
