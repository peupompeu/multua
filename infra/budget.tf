# Orçamento do projeto: aviso por email e bloqueio automático.
#
# - Emails para os administradores do faturamento a 50%, 90% e 100% de budget_alert
#   (padrão R$ 100) e quando o gasto chega ao bloqueio.
# - Ao chegar em budget_block (padrão R$ 120), a função multua-<env>-budget-guard põe
#   todos os serviços do Cloud Run em escala manual com 0 instâncias. Os dados ficam.
#   Para liberar: rode deploy/cloud.sh de novo.
#
# O Google atualiza o gasto algumas vezes por dia, então o bloqueio pode acontecer um
# pouco depois de passar do limite. A moeda tem de ser a da conta de faturamento.

locals {
  budget_on = var.budget_alert > 0
  # Serviços que a função para, em formato projects/<p>/locations/<r>/services/<nome>.
  guarded_services = concat(
    [for s in [google_cloud_run_v2_service.api, google_cloud_run_v2_service.backoffice, google_cloud_run_v2_service.webapp] :
    "projects/${var.project_id}/locations/${var.region}/services/${s.name}"],
    [for s in concat(google_cloud_run_v2_service.inference, google_cloud_run_v2_service.llm) :
    "projects/${var.project_id}/locations/${var.gpu_region}/services/${s.name}"],
  )
}

resource "google_pubsub_topic" "budget" {
  count      = local.budget_on ? 1 : 0
  name       = "${local.name}-budget"
  labels     = local.labels
  depends_on = [google_project_service.services]
}

resource "google_billing_budget" "main" {
  count           = local.budget_on ? 1 : 0
  billing_account = data.google_project.this.billing_account
  display_name    = "Multua ${var.environment}"

  budget_filter {
    projects        = ["projects/${data.google_project.this.number}"]
    calendar_period = "MONTH"
  }

  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(var.budget_alert)
    }
  }

  dynamic "threshold_rules" {
    for_each = toset([0.5, 0.9, 1.0, var.budget_block / var.budget_alert])
    content {
      threshold_percent = threshold_rules.value
    }
  }

  all_updates_rule {
    pubsub_topic   = google_pubsub_topic.budget[0].id
    schema_version = "1.0"
  }
}

# Função ---------------------------------------------------------------------

resource "google_service_account" "budget_guard" {
  count        = local.budget_on ? 1 : 0
  account_id   = "${local.name}-budget"
  display_name = "Multua bloqueio por orçamento (${var.environment})"
}

resource "google_project_iam_member" "budget_guard_run" {
  count   = local.budget_on ? 1 : 0
  project = var.project_id
  role    = "roles/run.developer"
  member  = "serviceAccount:${google_service_account.budget_guard[0].email}"
}

# Atualizar um serviço exige agir como a conta de serviço dele.
resource "google_service_account_iam_member" "budget_guard_acts_as" {
  for_each = local.budget_on ? merge(
    { api = google_service_account.api.name, web = google_service_account.web.name },
    var.enable_gpu ? { gpu = google_service_account.gpu[0].name } : {},
  ) : {}
  service_account_id = each.value
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.budget_guard[0].email}"
}

data "archive_file" "budget_guard" {
  type        = "zip"
  source_dir  = "${path.module}/functions/budget_guard"
  output_path = "${path.module}/.build/budget_guard.zip"
}

resource "google_storage_bucket" "functions" {
  count                       = local.budget_on ? 1 : 0
  name                        = "${var.project_id}-${local.name}-functions"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true
  labels                      = local.labels
}

resource "google_storage_bucket_object" "budget_guard" {
  count  = local.budget_on ? 1 : 0
  name   = "budget_guard-${data.archive_file.budget_guard.output_md5}.zip"
  bucket = google_storage_bucket.functions[0].name
  source = data.archive_file.budget_guard.output_path
}

resource "google_cloudfunctions2_function" "budget_guard" {
  count    = local.budget_on ? 1 : 0
  name     = "${local.name}-budget-guard"
  location = var.region
  labels   = local.labels

  build_config {
    runtime     = "python312"
    entry_point = "guard"
    source {
      storage_source {
        bucket = google_storage_bucket.functions[0].name
        object = google_storage_bucket_object.budget_guard[0].name
      }
    }
  }

  service_config {
    max_instance_count    = 1
    available_memory      = "256M"
    timeout_seconds       = 120
    service_account_email = google_service_account.budget_guard[0].email
    environment_variables = {
      BLOCK_AT = tostring(var.budget_block)
      SERVICES = jsonencode(local.guarded_services)
    }
  }

  event_trigger {
    trigger_region        = var.region
    event_type            = "google.cloud.pubsub.topic.v1.messagePublished"
    pubsub_topic          = google_pubsub_topic.budget[0].id
    retry_policy          = "RETRY_POLICY_DO_NOT_RETRY"
    service_account_email = google_service_account.budget_guard[0].email
  }

  depends_on = [google_project_service.services, google_project_iam_member.budget_guard_run]
}

# O gatilho do Eventarc chama a função com a conta dela.
resource "google_cloud_run_service_iam_member" "budget_guard_invoker" {
  count    = local.budget_on ? 1 : 0
  location = var.region
  service  = google_cloudfunctions2_function.budget_guard[0].name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.budget_guard[0].email}"
}
