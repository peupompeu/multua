terraform {
  # 1.11+: recursos efêmeros e argumentos somente escrita (senha do banco fora do estado).
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.23, < 8.0"
    }
    neon = {
      source = "neondatabase/neon"
      # Provedor oficial da Neon, ainda em beta: a versão fica fixa.
      version = "0.19.0-beta.5"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Estado remoto num bucket GCS. Configure com:
  #   terraform init -backend-config="bucket=<seu-bucket-de-estado>" -backend-config="prefix=multua/<ambiente>"
  backend "gcs" {}
}

provider "google" {
  project = var.project_id
  region  = var.region
  # A API de orçamentos precisa de um projeto de cota com credenciais de usuário.
  billing_project       = var.project_id
  user_project_override = true
}

# Lê a chave de NEON_API_KEY. Só é usado com database = "neon".
provider "neon" {}
