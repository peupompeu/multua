output "api_url" {
  value = google_cloud_run_v2_service.api.uri
}

output "backoffice_url" {
  value = google_cloud_run_v2_service.backoffice.uri
}

output "webapp_url" {
  value = google_cloud_run_v2_service.webapp.uri
}

output "artifact_registry" {
  description = "Prefixo das imagens: <registry>/api, <registry>/backoffice, <registry>/webapp"
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "admin_password_secret" {
  description = "Senha do admin inicial: gcloud secrets versions access latest --secret=<este nome>"
  value       = google_secret_manager_secret.admin_password.secret_id
}

output "anthropic_api_key_secret" {
  value = google_secret_manager_secret.anthropic_api_key.secret_id
}
