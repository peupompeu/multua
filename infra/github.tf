# Deploy automático pelo GitHub Actions (.github/workflows/deploy.yml), sem chave JSON.
#
# O GitHub entrega ao job um token OIDC; o Workload Identity Federation troca esse token
# por credenciais de curta duração da conta multua-<env>-deploy. Só um push (ou disparo
# manual) na main deste repositório passa pela condição abaixo: PRs, forks e outras
# branches não recebem credencial nenhuma.
#
# Primeira vez (do Mac, com o login do dono do projeto), porque a conta de deploy ainda
# não existe para aplicar a si mesma:
#   deploy/github-bootstrap.sh

variable "github_deploy" {
  description = "Cria a federação de identidade e a conta de serviço do deploy pelo GitHub Actions"
  type        = bool
  default     = true
}

variable "github_repository" {
  description = "Repositório (dono/nome) autorizado a fazer deploy"
  type        = string
  default     = "peupompeu/multua"
}

variable "github_repository_id" {
  description = "ID numérico do repositório no GitHub. Não muda se o repositório for renomeado ou recriado com o mesmo nome por outra pessoa."
  type        = string
  default     = "1494399408"
}

variable "github_deploy_ref" {
  description = "Única ref que pode fazer deploy"
  type        = string
  default     = "refs/heads/main"
}

locals {
  github_on = var.github_deploy
  # Com Terraform gerindo IAM, contas, segredos, Cloud Run, funções e o próprio pool, a
  # conta de deploy precisa de papéis de administração. O que limita o risco é a condição
  # da federação (só a main deste repositório), não a lista de papéis.
  deploy_roles = toset([
    "roles/editor",
    "roles/resourcemanager.projectIamAdmin",
    "roles/iam.serviceAccountAdmin",
    "roles/iam.serviceAccountUser",
    "roles/iam.workloadIdentityPoolAdmin",
    "roles/secretmanager.admin",
    "roles/run.admin",
    "roles/storage.admin",
    "roles/artifactregistry.admin",
    "roles/cloudfunctions.admin",
    "roles/pubsub.admin",
    "roles/serviceusage.serviceUsageAdmin",
    "roles/cloudbuild.builds.editor",
    "roles/billing.projectManager",
  ])
}

resource "google_service_account" "deploy" {
  count        = local.github_on ? 1 : 0
  account_id   = "${local.name}-deploy"
  display_name = "Multua deploy pelo GitHub Actions (${var.environment})"
}

resource "google_project_iam_member" "deploy" {
  for_each = local.github_on ? local.deploy_roles : toset([])
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.deploy[0].email}"
}

# O orçamento (budget.tf) mora na conta de faturamento, fora do projeto.
resource "google_billing_account_iam_member" "deploy_budget" {
  count              = local.github_on && local.budget_on ? 1 : 0
  billing_account_id = data.google_project.this.billing_account
  role               = "roles/billing.costsManager"
  member             = "serviceAccount:${google_service_account.deploy[0].email}"
}

resource "google_iam_workload_identity_pool" "github" {
  count                     = local.github_on ? 1 : 0
  workload_identity_pool_id = "${local.name}-github"
  display_name              = "GitHub (${var.environment})"
  description               = "Tokens OIDC do GitHub Actions de ${var.github_repository}"
  depends_on                = [google_project_service.services]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  count                              = local.github_on ? 1 : 0
  workload_identity_pool_id          = google_iam_workload_identity_pool.github[0].workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub Actions"

  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository"    = "assertion.repository"
    "attribute.repository_id" = "assertion.repository_id"
    "attribute.ref"           = "assertion.ref"
    "attribute.event_name"    = "assertion.event_name"
  }

  attribute_condition = join(" && ", [
    "assertion.repository_id == '${var.github_repository_id}'",
    "assertion.ref == '${var.github_deploy_ref}'",
    "assertion.event_name in ['push', 'workflow_dispatch']",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "deploy_wif" {
  count              = local.github_on ? 1 : 0
  service_account_id = google_service_account.deploy[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github[0].name}/attribute.repository_id/${var.github_repository_id}"
}

# A chave da Neon também mora no Secret Manager: o deploy (do Mac ou do GitHub) lê daqui.
# O Terraform cria o segredo, nunca a versão. Grave com:
#   pbpaste | tr -d '\n' | gcloud secrets versions add multua-<env>-neon-api-key --data-file=-
resource "google_secret_manager_secret" "neon_api_key" {
  secret_id = "${local.name}-neon-api-key"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}

resource "google_secret_manager_secret_iam_member" "deploy_neon" {
  count     = local.github_on ? 1 : 0
  secret_id = google_secret_manager_secret.neon_api_key.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.deploy[0].email}"
}

output "github_workload_identity_provider" {
  description = "Valor de workload_identity_provider no .github/workflows/deploy.yml"
  value       = local.github_on ? google_iam_workload_identity_pool_provider.github[0].name : null
}

output "github_deploy_service_account" {
  description = "Conta de serviço usada pelo deploy do GitHub Actions"
  value       = local.github_on ? google_service_account.deploy[0].email : null
}
