locals {
  name   = "multua-${var.environment}"
  labels = { app = "multua", env = var.environment }
}

# APIs do Google necessárias
resource "google_project_service" "services" {
  for_each = toset([
    "run.googleapis.com",
    "sqladmin.googleapis.com",
    "secretmanager.googleapis.com",
    "artifactregistry.googleapis.com",
    "iam.googleapis.com",
    "cloudbuild.googleapis.com",
  ])
  service            = each.value
  disable_on_destroy = false
}

# Repositório de imagens Docker
resource "google_artifact_registry_repository" "images" {
  repository_id = "multua"
  location      = var.region
  format        = "DOCKER"
  description   = "Imagens do Multua (api, backoffice, webapp)"
  labels        = local.labels
  depends_on    = [google_project_service.services]
}
