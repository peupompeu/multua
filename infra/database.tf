# Banco Postgres da API. Duas opções (variável `database`):
#
# - neon (padrão): Postgres serverless da Neon, que desliga sozinho depois de 5 min sem conexões e
#   não cobra computação parada (só o armazenamento). Acorda em algumas centenas de ms no próximo
#   pedido. Precisa de NEON_API_KEY no ambiente de quem roda o Terraform.
# - cloudsql: Cloud SQL do Google. Fica ligado 24 h (US$ 10 a 30 por mês mesmo sem uso), mas tem
#   alta disponibilidade regional e conexão privada pelo conector. Bom para prod com muito uso.

locals {
  use_neon     = var.database == "neon"
  use_cloudsql = var.database == "cloudsql"
}

# Neon --------------------------------------------------------------------

resource "neon_project" "main" {
  count      = local.use_neon ? 1 : 0
  name       = local.name
  org_id     = var.neon_org_id != "" ? var.neon_org_id : null
  region_id  = var.neon_region
  pg_version = 17

  # Banco e usuário criados no branch principal.
  database_name = "multua"
  database_user = "multua_api"

  # Computação mínima 0,25 CU; sobe até neon_max_cu com carga e desliga sem uso.
  autoscaling_limit_min_cu = 0.25
  autoscaling_limit_max_cu = var.neon_max_cu
  # Nulo = padrão do plano (5 min; no plano gratuito não dá para mudar).
  suspend_timeout_seconds = var.neon_suspend_seconds
}

# A URL de conexão (com senha) é lida na hora e gravada só no Secret Manager: não vai para o estado.
ephemeral "neon_connection_uri" "api" {
  count      = local.use_neon ? 1 : 0
  project_id = neon_project.main[0].id
  branch_id  = neon_project.main[0].default_branch_id
  database   = neon_project.main[0].database_name
  role       = neon_project.main[0].database_user
}

# Cloud SQL ---------------------------------------------------------------

resource "google_sql_database_instance" "main" {
  count            = local.use_cloudsql ? 1 : 0
  name             = "${local.name}-pg"
  database_version = "POSTGRES_16"
  region           = var.region

  settings {
    tier              = var.db_tier
    edition           = "ENTERPRISE"
    availability_type = var.db_high_availability ? "REGIONAL" : "ZONAL"
    disk_autoresize   = true
    user_labels       = local.labels

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
    }

    ip_configuration {
      # IP público sem redes autorizadas: o acesso é só pelo conector do Cloud SQL (IAM).
      ipv4_enabled = true
      ssl_mode     = "ENCRYPTED_ONLY"
    }

    insights_config {
      query_insights_enabled = true
    }
  }

  deletion_protection = var.environment == "prod"
  depends_on          = [google_project_service.services]
}

resource "google_sql_database" "multua" {
  count    = local.use_cloudsql ? 1 : 0
  name     = "multua"
  instance = google_sql_database_instance.main[0].name
}

resource "random_password" "db" {
  count   = local.use_cloudsql ? 1 : 0
  length  = 32
  special = false
}

resource "google_sql_user" "api" {
  count    = local.use_cloudsql ? 1 : 0
  name     = "multua_api"
  instance = google_sql_database_instance.main[0].name
  password = random_password.db[0].result
}

# Estados antigos (antes da opção Neon) tinham o Cloud SQL sem count.
moved {
  from = google_sql_database_instance.main
  to   = google_sql_database_instance.main[0]
}
moved {
  from = google_sql_database.multua
  to   = google_sql_database.multua[0]
}
moved {
  from = random_password.db
  to   = random_password.db[0]
}
moved {
  from = google_sql_user.api
  to   = google_sql_user.api[0]
}
moved {
  from = google_project_iam_member.api_sql
  to   = google_project_iam_member.api_sql[0]
}
