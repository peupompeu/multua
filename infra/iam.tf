resource "google_service_account" "api" {
  account_id   = "${local.name}-api"
  display_name = "Multua API (${var.environment})"
}

resource "google_project_iam_member" "api_sql" {
  count   = local.use_cloudsql ? 1 : 0
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.api.email}"
}

resource "google_secret_manager_secret_iam_member" "api_secrets" {
  for_each = merge(
    {
      database_url      = google_secret_manager_secret.database_url.id
      anthropic_api_key = google_secret_manager_secret.anthropic_api_key.id
      admin_password    = google_secret_manager_secret.admin_password.id
      resend_api_key    = google_secret_manager_secret.resend_api_key.id
    },
    { for k, s in google_secret_manager_secret.generated : k => s.id },
    { for k, s in google_secret_manager_secret.provider : k => s.id },
  )
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.api.email}"
}

# Conta mínima para os serviços web estáticos (não acessam nada)
resource "google_service_account" "web" {
  account_id   = "${local.name}-web"
  display_name = "Multua web estático (${var.environment})"
}

# Serviços com GPU: leem só os próprios tokens.
resource "google_service_account" "gpu" {
  count        = var.enable_gpu ? 1 : 0
  account_id   = "${local.name}-gpu"
  display_name = "Multua GPU (${var.environment})"
}

resource "google_secret_manager_secret_iam_member" "gpu_secrets" {
  for_each = var.enable_gpu ? {
    inference_token = google_secret_manager_secret.generated["inference-token"].id
    llm_api_key     = google_secret_manager_secret.generated["llm-api-key"].id
  } : {}
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.gpu[0].email}"
}

# Cloud Build com conta própria (projetos novos não dão permissão à conta padrão).
# Usada por deploy/cloud.sh: gcloud builds submit --service-account=...
resource "google_service_account" "build" {
  account_id   = "${local.name}-build"
  display_name = "Multua build de imagens (${var.environment})"
}

resource "google_project_iam_member" "build" {
  for_each = toset([
    "roles/artifactregistry.writer",
    "roles/logging.logWriter",
    "roles/storage.objectViewer",
  ])
  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.build.email}"
}

# Texto pelo Vertex AI (modelos abertos gerenciados).
resource "google_project_iam_member" "api_vertex" {
  count   = var.llm_vertex_model != "" ? 1 : 0
  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = "serviceAccount:${google_service_account.api.email}"
}
