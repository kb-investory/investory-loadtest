output "main_api_internal_ip" {
  value = google_compute_instance.loadtest_main_api.network_interface[0].network_ip
}

output "sim_api_internal_ip" {
  value = google_compute_instance.loadtest_sim_api.network_interface[0].network_ip
}

output "mock_broker_internal_ip" {
  value = google_compute_instance.loadtest_mock_broker.network_interface[0].network_ip
}

output "k6_runner_ssh" {
  value = "gcloud compute ssh loadtest-k6-runner --project=${var.project_id} --zone=${var.zone_app} --tunnel-through-iap"
}

output "main_api_ssh" {
  value = "gcloud compute ssh loadtest-api-main-server --project=${var.project_id} --zone=${var.zone_app} --tunnel-through-iap"
}

output "sim_api_ssh" {
  value = "gcloud compute ssh loadtest-api-simulation-server --project=${var.project_id} --zone=${var.zone_app} --tunnel-through-iap"
}

output "mock_broker_ssh" {
  value = "gcloud compute ssh loadtest-mock-server --project=${var.project_id} --zone=${var.zone_mock} --tunnel-through-iap"
}

output "db_public_ip" {
  value = google_sql_database_instance.loadtest.public_ip_address
}

output "db_name" {
  value = google_sql_database.app.name
}

output "db_user" {
  value = google_sql_user.app.name
}

output "db_password" {
  value     = random_password.db.result
  sensitive = true
}
