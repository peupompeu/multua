# Pesos dos modelos num bucket do GCS, montado nos serviços com GPU em /models.
#
# Sem isso, cada partida a frio baixaria dezenas de GB do Hugging Face (minutos).
# Com o bucket na mesma região da GPU, o contêiner lê os pesos direto da rede do Google.
#
# O bucket é preenchido uma vez pelo job `multua-<env>-prefetch` (CPU, sem GPU):
#   gcloud run jobs execute multua-<env>-prefetch --region <gpu_region> --wait
# Rode de novo depois de trocar um modelo (`models_to_prefetch` ou `llm_hf_model`).

locals {
  models_bucket = "${var.project_id}-${local.name}-models"
  # Pasta de cada modelo dentro do bucket (o nome do repositório, sem o dono).
  prefetch_models = distinct(concat(var.models_to_prefetch, local.llm_on_gpu ? [var.llm_hf_model] : []))
  model_dir       = { for repo in local.prefetch_models : repo => "/models/${element(split("/", repo), 1)}" }
}

resource "google_storage_bucket" "models" {
  name                        = local.models_bucket
  location                    = var.gpu_region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = var.environment != "prod"
  labels                      = local.labels
  depends_on                  = [google_project_service.services]
}

resource "google_service_account" "prefetch" {
  account_id   = "${local.name}-prefetch"
  display_name = "Multua download de modelos (${var.environment})"
}

resource "google_storage_bucket_iam_member" "prefetch_writes" {
  bucket = google_storage_bucket.models.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.prefetch.email}"
}

resource "google_storage_bucket_iam_member" "gpu_reads" {
  count  = var.enable_gpu ? 1 : 0
  bucket = google_storage_bucket.models.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.gpu[0].email}"
}

resource "google_cloud_run_v2_job" "prefetch" {
  name                = "${local.name}-prefetch"
  location            = var.gpu_region
  deletion_protection = false
  labels              = local.labels

  template {
    task_count = 1
    template {
      service_account = google_service_account.prefetch.email
      timeout         = "7200s"
      max_retries     = 1

      volumes {
        name = "models"
        gcs {
          bucket    = google_storage_bucket.models.name
          read_only = false
        }
      }

      containers {
        image   = "python:3.12-slim"
        command = ["sh", "-c"]
        # local_dir grava arquivos de verdade (sem os links simbólicos do cache do HF),
        # que é o que o GCS montado entende bem. Cada arquivo em escrita fica na memória
        # até subir (shards de ~4 GB): poucos downloads em paralelo e 16 GiB.
        args = [<<-EOT
          pip install --quiet --root-user-action=ignore 'huggingface_hub[hf_xet]>=1.5' &&
          python - <<'PY'
          import os
          from huggingface_hub import snapshot_download
          for repo in os.environ["MODELS"].split(","):
              dest = "/models/" + repo.split("/")[-1]
              print("baixando", repo, "->", dest, flush=True)
              snapshot_download(repo, local_dir=dest, max_workers=2)
          print("pronto", flush=True)
          PY
        EOT
        ]
        env {
          name  = "MODELS"
          value = join(",", local.prefetch_models)
        }
        env {
          name  = "HF_HUB_DISABLE_PROGRESS_BARS"
          value = "1"
        }
        resources {
          limits = { cpu = "4", memory = "16Gi" }
        }
        volume_mounts {
          name       = "models"
          mount_path = "/models"
        }
      }
    }
  }

  depends_on = [google_storage_bucket_iam_member.prefetch_writes]
}
