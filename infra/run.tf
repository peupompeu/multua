data "google_project" "this" {}

locals {
  # URL determinística do Cloud Run (evita dependência circular com o próprio serviço).
  api_public_url = "https://${local.name}-api-${data.google_project.this.number}.${var.region}.run.app"
  use_vertex     = var.llm_vertex_model != ""
  llm_on_gpu     = var.enable_gpu && !local.use_vertex
  vertex_host    = var.llm_vertex_location == "global" ? "aiplatform.googleapis.com" : "${var.llm_vertex_location}-aiplatform.googleapis.com"
  llm_base_url = (local.use_vertex
    ? "https://${local.vertex_host}/v1/projects/${var.project_id}/locations/${var.llm_vertex_location}/endpoints/openapi"
  : local.llm_on_gpu ? google_cloud_run_v2_service.llm[0].uri : var.llm_base_url)
  inference_url = local.inference_on_cloudrun ? google_cloud_run_v2_service.inference[0].uri : var.inference_url

  api_plain_env = {
    CLAUDE_MODEL        = var.claude_model
    ADMIN_EMAIL         = var.admin_email
    LLM_PROVIDER        = var.llm_provider
    LLM_BASE_URL        = local.llm_base_url
    LLM_MODEL           = local.use_vertex ? var.llm_vertex_model : var.llm_hf_model
    INFERENCE_URL       = local.inference_url
    PUBLIC_API_URL      = local.api_public_url
    APP_URL             = google_cloud_run_v2_service.webapp.uri
    SLACK_CLIENT_ID     = var.slack_client_id
    GOOGLE_CLIENT_ID    = var.google_client_id
    MICROSOFT_CLIENT_ID = var.microsoft_client_id
    MICROSOFT_TENANT    = var.microsoft_tenant
    EMAIL_FROM          = var.email_from
  }
  api_secret_env = {
    TOKEN_ENCRYPTION_KEY    = google_secret_manager_secret.generated["token-encryption-key"].secret_id
    INFERENCE_TOKEN         = google_secret_manager_secret.generated["inference-token"].secret_id
    LLM_API_KEY             = google_secret_manager_secret.generated["llm-api-key"].secret_id
    SLACK_CLIENT_SECRET     = google_secret_manager_secret.provider["slack-client-secret"].secret_id
    SLACK_SIGNING_SECRET    = google_secret_manager_secret.provider["slack-signing-secret"].secret_id
    GOOGLE_CLIENT_SECRET    = google_secret_manager_secret.provider["google-client-secret"].secret_id
    MICROSOFT_CLIENT_SECRET = google_secret_manager_secret.provider["microsoft-client-secret"].secret_id
    WHATSAPP_APP_SECRET     = google_secret_manager_secret.provider["whatsapp-app-secret"].secret_id
    WHATSAPP_VERIFY_TOKEN   = google_secret_manager_secret.provider["whatsapp-verify-token"].secret_id
    RESEND_API_KEY          = google_secret_manager_secret.resend_api_key.secret_id
  }

  cors_origins = concat(
    [google_cloud_run_v2_service.backoffice.uri, google_cloud_run_v2_service.webapp.uri],
    var.extra_cors_origins,
  )
}

resource "google_cloud_run_v2_service" "api" {
  name                = "${local.name}-api"
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = var.environment == "prod"
  labels              = local.labels

  # Explícito para o apply desfazer o bloqueio por orçamento (budget.tf), que põe 0 manual.
  scaling {
    scaling_mode = "AUTOMATIC"
  }

  template {
    service_account = google_service_account.api.email
    # Respostas do clone chegam em streaming (SSE): timeout generoso.
    timeout = "900s"

    scaling {
      min_instance_count = var.api_min_instances
      max_instance_count = var.api_max_instances
    }

    dynamic "volumes" {
      for_each = local.use_cloudsql ? [1] : []
      content {
        name = "cloudsql"
        cloud_sql_instance {
          instances = [google_sql_database_instance.main[0].connection_name]
        }
      }
    }

    containers {
      image = var.api_image
      ports {
        container_port = 8080
      }
      resources {
        # Mídia gerada e referências passam pela memória da API.
        limits = { cpu = "1", memory = "1Gi" }
      }

      env {
        name  = "CORS_ORIGINS"
        value = join(",", local.cors_origins)
      }
      dynamic "env" {
        for_each = { for k, v in local.api_plain_env : k => v if v != "" }
        content {
          name  = env.key
          value = env.value
        }
      }
      dynamic "env" {
        for_each = local.api_secret_env
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = env.value
              version = "latest"
            }
          }
        }
      }
      env {
        name = "DATABASE_URL"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.database_url.secret_id
            version = "latest"
          }
        }
      }
      env {
        name = "ANTHROPIC_API_KEY"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.anthropic_api_key.secret_id
            version = "latest"
          }
        }
      }
      env {
        name = "ADMIN_PASSWORD"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.admin_password.secret_id
            version = "latest"
          }
        }
      }

      dynamic "volume_mounts" {
        for_each = local.use_cloudsql ? [1] : []
        content {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }
      }

      startup_probe {
        http_get {
          path = "/health"
        }
      }
    }
  }

  depends_on = [
    google_secret_manager_secret_iam_member.api_secrets,
    google_project_iam_member.api_sql,
    google_secret_manager_secret_version.database_url,
    google_secret_manager_secret_version.database_url_neon,
    google_secret_manager_secret_version.anthropic_api_key_placeholder,
    google_secret_manager_secret_version.admin_password,
    google_secret_manager_secret_version.generated,
    google_secret_manager_secret_version.provider_placeholder,
  ]
}

resource "google_cloud_run_v2_service" "backoffice" {
  name                = "${local.name}-backoffice"
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = false
  labels              = local.labels

  # Explícito para o apply desfazer o bloqueio por orçamento (budget.tf), que põe 0 manual.
  scaling {
    scaling_mode = "AUTOMATIC"
  }

  template {
    service_account = google_service_account.web.email
    scaling {
      min_instance_count = 0
      max_instance_count = 3
    }
    containers {
      image = var.backoffice_image
      ports {
        container_port = 8080
      }
      resources {
        # O Cloud Run não aceita menos de 512 Mi com a CPU sempre alocada.
        limits = { cpu = "1", memory = "512Mi" }
      }
    }
  }
  depends_on = [google_project_service.services]
}

resource "google_cloud_run_v2_service" "webapp" {
  name                = "${local.name}-webapp"
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = false
  labels              = local.labels

  # Explícito para o apply desfazer o bloqueio por orçamento (budget.tf), que põe 0 manual.
  scaling {
    scaling_mode = "AUTOMATIC"
  }

  template {
    service_account = google_service_account.web.email
    scaling {
      min_instance_count = 0
      max_instance_count = 5
    }
    containers {
      image = var.webapp_image
      ports {
        container_port = 8080
      }
      resources {
        # O Cloud Run não aceita menos de 512 Mi com a CPU sempre alocada.
        limits = { cpu = "1", memory = "512Mi" }
      }
    }
  }
  depends_on = [google_project_service.services]
}

# Os três serviços são públicos; a API faz a própria autenticação.
resource "google_cloud_run_v2_service_iam_member" "public" {
  for_each = {
    api        = google_cloud_run_v2_service.api.name
    backoffice = google_cloud_run_v2_service.backoffice.name
    webapp     = google_cloud_run_v2_service.webapp.name
  }
  name     = each.value
  location = var.region
  role     = "roles/run.invoker"
  member   = "allUsers"
}
