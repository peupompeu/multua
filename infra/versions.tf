terraform {
  required_version = ">= 1.6"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 8.0"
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
}
