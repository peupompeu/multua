resource "google_service_account" "api" {
  account_id   = "${local.name}-api"
  display_name = "Multua API (${var.environment})"
}

resource "google_project_iam_member" "api_sql" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.api.email}"
}

resource "google_secret_manager_secret_iam_member" "api_secrets" {
  for_each = {
    database_url      = google_secret_manager_secret.database_url.id
    anthropic_api_key = google_secret_manager_secret.anthropic_api_key.id
    admin_password    = google_secret_manager_secret.admin_password.id
  }
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.api.email}"
}

# Conta mínima para os serviços web estáticos (não acessam nada)
resource "google_service_account" "web" {
  account_id   = "${local.name}-web"
  display_name = "Multua web estático (${var.environment})"
}
