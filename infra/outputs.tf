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

output "llm_url" {
  value = var.enable_gpu ? google_cloud_run_v2_service.llm[0].uri : null
}

output "inference_url" {
  value = var.enable_gpu ? google_cloud_run_v2_service.inference[0].uri : null
}

output "oauth_redirect_uris" {
  description = "Cadastre estas URLs de retorno nos apps OAuth de Slack, Google e Microsoft"
  value = {
    slack     = "${local.api_public_url}/oauth/slack/callback"
    google    = "${local.api_public_url}/oauth/google/callback"
    microsoft = "${local.api_public_url}/oauth/microsoft/callback"
  }
}

output "webhook_urls" {
  value = {
    slack    = "${local.api_public_url}/webhooks/slack"
    whatsapp = "${local.api_public_url}/webhooks/whatsapp"
  }
}

output "database" {
  description = "Onde está o banco: host da Neon ou conexão do Cloud SQL"
  value = local.use_neon ? {
    provider = "neon"
    host     = neon_project.main[0].database_host
    project  = neon_project.main[0].id
    } : {
    provider = "cloudsql"
    host     = google_sql_database_instance.main[0].connection_name
    project  = var.project_id
  }
}

output "build_service_account" {
  value = google_service_account.build.id
}

output "prefetch_job" {
  description = "Copia os pesos para o bucket: gcloud run jobs execute <este nome> --region <gpu_region> --wait"
  value       = google_cloud_run_v2_job.prefetch.name
}

output "models_bucket" {
  value = google_storage_bucket.models.name
}
