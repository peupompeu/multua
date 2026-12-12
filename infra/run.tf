locals {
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

  template {
    service_account = google_service_account.api.email
    # Respostas do clone chegam em streaming (SSE): timeout generoso.
    timeout = "900s"

    scaling {
      min_instance_count = var.api_min_instances
      max_instance_count = var.api_max_instances
    }

    volumes {
      name = "cloudsql"
      cloud_sql_instance {
        instances = [google_sql_database_instance.main.connection_name]
      }
    }

    containers {
      image = var.api_image
      ports {
        container_port = 8080
      }
      resources {
        limits = { cpu = "1", memory = "512Mi" }
      }

      env {
        name  = "CLAUDE_MODEL"
        value = var.claude_model
      }
      env {
        name  = "CORS_ORIGINS"
        value = join(",", local.cors_origins)
      }
      env {
        name  = "ADMIN_EMAIL"
        value = var.admin_email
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

      volume_mounts {
        name       = "cloudsql"
        mount_path = "/cloudsql"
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
    google_secret_manager_secret_version.anthropic_api_key_placeholder,
    google_secret_manager_secret_version.admin_password,
  ]
}

resource "google_cloud_run_v2_service" "backoffice" {
  name                = "${local.name}-backoffice"
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = false
  labels              = local.labels

  template {
    service_account = google_service_account.web.email
    scaling {
      max_instance_count = 3
    }
    containers {
      image = var.backoffice_image
      ports {
        container_port = 8080
      }
      resources {
        limits = { cpu = "1", memory = "256Mi" }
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

  template {
    service_account = google_service_account.web.email
    scaling {
      max_instance_count = 5
    }
    containers {
      image = var.webapp_image
      ports {
        container_port = 8080
      }
      resources {
        limits = { cpu = "1", memory = "256Mi" }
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
