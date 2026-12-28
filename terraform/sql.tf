# Mirrors investory-mysql-db (production) settings so the DB-side capacity
# ceiling in the test is representative, not a guess. Network exposure
# is deliberately loose (public IP, 0.0.0.0/0, no forced SSL) because this
# instance is short-lived (apply right before a test run, destroy right
# after), so the exposure window is small. Tighten to Private
# Service Access if this ever becomes long-lived.

resource "random_password" "db" {
  length  = 24
  special = false # avoid shell-quoting pain when this ends up in .env files
}

resource "google_sql_database_instance" "loadtest" {
  name             = "investory-mysql-db-loadtest"
  database_version = var.db_version
  region           = var.region

  deletion_protection = false # this is a throwaway instance, destroy must work cleanly

  settings {
    tier              = var.db_tier
    edition           = var.db_edition
    availability_type = "ZONAL"
    disk_type         = "PD_SSD"
    disk_size         = var.db_disk_size_gb
    disk_autoresize   = false
    activation_policy = "ALWAYS"

    location_preference {
      zone = var.db_zone
    }

    data_cache_config {
      data_cache_enabled = true
    }

    database_flags {
      name  = "cloudsql_iam_authentication"
      value = "on"
    }

    ip_configuration {
      ipv4_enabled = true
      ssl_mode     = "ALLOW_UNENCRYPTED_AND_ENCRYPTED"
      authorized_networks {
        name  = "open-for-loadtest-duration"
        value = "0.0.0.0/0"
      }
    }

    backup_configuration {
      enabled = false # throwaway data, no need to pay for backups
    }

    # 쿼리별 레이턴시/락 대기를 Console에서 바로 볼 수 있게 켠다 — #207에서 수동으로
    # performance_schema.data_lock_waits를 조회하며 확인했던 걸 대체.
    insights_config {
      query_insights_enabled  = true
      query_string_length     = 4500
      record_application_tags = true
      record_client_address   = true
    }
  }
}

resource "google_sql_database" "app" {
  name     = var.db_name
  instance = google_sql_database_instance.loadtest.name
}

resource "google_sql_user" "app" {
  name     = var.db_user
  instance = google_sql_database_instance.loadtest.name
  password = random_password.db.result
}
