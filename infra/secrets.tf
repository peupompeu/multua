# Segredos da API. A chave da Anthropic é criada vazia: adicione a versão com
#   echo -n "$ANTHROPIC_API_KEY" | gcloud secrets versions add multua-<env>-anthropic-api-key --data-file=-

resource "google_secret_manager_secret" "database_url" {
  secret_id = "${local.name}-database-url"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}

resource "google_secret_manager_secret_version" "database_url" {
  secret      = google_secret_manager_secret.database_url.id
  secret_data = "postgres://${google_sql_user.api.name}:${random_password.db.result}@/${google_sql_database.multua.name}?host=/cloudsql/${google_sql_database_instance.main.connection_name}"
}

resource "google_secret_manager_secret" "anthropic_api_key" {
  secret_id = "${local.name}-anthropic-api-key"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}

# Valor provisório para o Cloud Run subir; troque pela chave real (comando acima).
resource "google_secret_manager_secret_version" "anthropic_api_key_placeholder" {
  secret      = google_secret_manager_secret.anthropic_api_key.id
  secret_data = "defina-a-chave-real"
  lifecycle {
    ignore_changes = [secret_data]
  }
}

resource "random_password" "admin" {
  length  = 24
  special = false
}

resource "google_secret_manager_secret" "admin_password" {
  secret_id = "${local.name}-admin-password"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}

resource "google_secret_manager_secret_version" "admin_password" {
  secret      = google_secret_manager_secret.admin_password.id
  secret_data = random_password.admin.result
}

# Segredos gerados aqui mesmo --------------------------------------------

# Chave do cofre de tokens dos conectores (AES-256-GCM, 32 bytes).
resource "random_bytes" "token_encryption_key" {
  length = 32
}

resource "random_password" "inference_token" {
  length  = 40
  special = false
}

resource "random_password" "llm_api_key" {
  length  = 40
  special = false
}

locals {
  generated_secrets = {
    token-encryption-key = random_bytes.token_encryption_key.base64
    inference-token      = random_password.inference_token.result
    llm-api-key          = random_password.llm_api_key.result
  }
  # Segredos dos provedores: criados com um valor aleatório e trocados à mão com
  #   echo -n "<valor>" | gcloud secrets versions add multua-<env>-<nome> --data-file=-
  provider_secrets = toset([
    "slack-client-secret",
    "slack-signing-secret",
    "google-client-secret",
    "microsoft-client-secret",
    "whatsapp-app-secret",
    "whatsapp-verify-token",
  ])
}

resource "google_secret_manager_secret" "generated" {
  for_each  = local.generated_secrets
  secret_id = "${local.name}-${each.key}"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}

resource "google_secret_manager_secret_version" "generated" {
  for_each    = local.generated_secrets
  secret      = google_secret_manager_secret.generated[each.key].id
  secret_data = each.value
}

resource "random_password" "provider_placeholder" {
  for_each = local.provider_secrets
  length   = 32
  special  = false
}

resource "google_secret_manager_secret" "provider" {
  for_each  = local.provider_secrets
  secret_id = "${local.name}-${each.key}"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}

resource "google_secret_manager_secret_version" "provider_placeholder" {
  for_each    = local.provider_secrets
  secret      = google_secret_manager_secret.provider[each.key].id
  secret_data = random_password.provider_placeholder[each.key].result
  lifecycle {
    ignore_changes = [secret_data]
  }
}
