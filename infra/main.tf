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
    "storage.googleapis.com",
    "aiplatform.googleapis.com",
    "billingbudgets.googleapis.com",
    "cloudbilling.googleapis.com",
    "pubsub.googleapis.com",
    "cloudfunctions.googleapis.com",
    "eventarc.googleapis.com",
    # Deploy pelo GitHub Actions (github.tf): troca do token OIDC e credenciais curtas.
    "sts.googleapis.com",
    "iamcredentials.googleapis.com",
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

# Registro na região da GPU, para a imagem da inferência (~10 GB) não cruzar continentes
# a cada partida a frio.
resource "google_artifact_registry_repository" "gpu_images" {
  count         = var.gpu_region != var.region ? 1 : 0
  repository_id = "multua"
  location      = var.gpu_region
  format        = "DOCKER"
  description   = "Imagem da inferência com GPU"
  labels        = local.labels
  depends_on    = [google_project_service.services]
}
