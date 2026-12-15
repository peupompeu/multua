# Modelos open source em Cloud Run com GPU (opcional: enable_gpu = true).
#
# - multua-llm: vLLM servindo o Qwen4 35B-A3B com API compatível com OpenAI.
# - multua-inference: voz (Qwen3-TTS), imagem (FLUX.2 klein 4B), vídeo (MuseTalk)
#   e transcrição (Whisper), ver inference/.
#
# Os dois ficam públicos na rede mas exigem token (VLLM_API_KEY / INFERENCE_TOKEN),
# que só a API conhece. Escalam a zero: o primeiro pedido depois de ocioso espera
# o modelo carregar (alguns minutos no LLM).

resource "google_cloud_run_v2_service" "llm" {
  count               = local.llm_on_gpu ? 1 : 0
  name                = "${local.name}-llm"
  location            = var.gpu_region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = false
  labels              = local.labels

  # Explícito para o apply desfazer o bloqueio por orçamento (budget.tf), que põe 0 manual.
  scaling {
    scaling_mode = "AUTOMATIC"
  }

  template {
    service_account                  = google_service_account.gpu[0].email
    timeout                          = "900s"
    gpu_zonal_redundancy_disabled    = true
    max_instance_request_concurrency = 32

    scaling {
      min_instance_count = 0
      max_instance_count = var.gpu_max_instances
    }

    node_selector {
      accelerator = var.llm_gpu
    }

    volumes {
      name = "models"
      gcs {
        bucket    = google_storage_bucket.models.name
        read_only = true
      }
    }

    containers {
      image = var.llm_image
      args = concat([
        # Lê do bucket quando o modelo foi baixado pelo job de prefetch; senão, do Hugging Face.
        "--model", lookup(local.model_dir, var.llm_hf_model, var.llm_hf_model),
        "--served-model-name", var.llm_hf_model,
        "--port", "8000",
        "--max-model-len", tostring(var.llm_max_model_len),
        "--gpu-memory-utilization", "0.92",
        "--enable-prefix-caching",
        # Lê cada shard inteiro de uma vez. Com mmap preguiçoso sobre o bucket montado
        # (gcsfuse) a leitura caía para ~4 MB/s e a subida passava de 1 h.
        "--safetensors-load-strategy", "eager",
        # Só texto: a ligação não manda imagem. Evita o encoder de visão, cujo kernel na
        # imagem qwen4 foi compilado para um CUDA mais novo que o driver do Cloud Run.
        "--limit-mm-per-prompt", jsonencode({ image = 0, video = 0 }),
        "--trust-remote-code",
        "--kv-cache-dtype", "fp8",
        "--enable-auto-tool-choice",
        "--tool-call-parser", var.llm_tool_parser,
        "--reasoning-parser", var.llm_reasoning_parser,
      ], var.llm_extra_args)
      ports {
        container_port = 8000
      }
      volume_mounts {
        name       = "models"
        mount_path = "/models"
      }
      resources {
        limits = {
          cpu = var.llm_gpu == "nvidia-l4" ? "8" : "20"
          # O Qwen4 deixa a tabela de n-gramas (~20 GB em FP8) na RAM do host.
          memory           = var.llm_gpu == "nvidia-l4" ? "32Gi" : "80Gi"
          "nvidia.com/gpu" = "1"
        }
        cpu_idle          = false
        startup_cpu_boost = true
      }
      env {
        name = "VLLM_API_KEY"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.generated["llm-api-key"].secret_id
            version = "latest"
          }
        }
      }
      startup_probe {
        tcp_socket {
          port = 8000
        }
        initial_delay_seconds = 60
        period_seconds        = 10
        # Leitura eager dos pesos (~15 min no 35B) mais os CUDA graphs: até 31 min.
        failure_threshold = 180
      }
    }
  }

  # Carregar ~35 GB de pesos na GPU leva vários minutos na primeira revisão.
  timeouts {
    create = "40m"
    update = "40m"
  }

  depends_on = [google_secret_manager_secret_iam_member.gpu_secrets, google_storage_bucket_iam_member.gpu_reads]
}

resource "google_cloud_run_v2_service" "inference" {
  count               = local.inference_on_cloudrun ? 1 : 0
  name                = "${local.name}-inference"
  location            = var.gpu_region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = false
  labels              = local.labels

  # Explícito para o apply desfazer o bloqueio por orçamento (budget.tf), que põe 0 manual.
  scaling {
    scaling_mode = "AUTOMATIC"
  }

  template {
    service_account                  = google_service_account.gpu[0].email
    timeout                          = "900s"
    gpu_zonal_redundancy_disabled    = true
    max_instance_request_concurrency = 2

    scaling {
      min_instance_count = 0
      max_instance_count = var.gpu_max_instances
    }

    node_selector {
      accelerator = "nvidia-l4"
    }

    volumes {
      name = "models"
      gcs {
        bucket    = google_storage_bucket.models.name
        read_only = true
      }
    }

    containers {
      image = var.inference_image
      ports {
        container_port = 8080
      }
      volume_mounts {
        name       = "models"
        mount_path = "/models"
      }
      resources {
        # Cobrado pelo tempo todo da instância, inclusive ociosa: o mínimo da L4 (4 CPU, 16 GiB)
        # custa ~26% menos por hora que 8 CPU e 32 GiB.
        limits = {
          cpu              = var.inference_cpu
          memory           = var.inference_memory
          "nvidia.com/gpu" = "1"
        }
        cpu_idle          = false
        startup_cpu_boost = true
      }
      env {
        name  = "MULTUA_BACKEND"
        value = "models"
      }
      # Voz clonada ao vivo: Qwen3-TTS 1.7B em CUDA graphs, em trechos de ~0,33 s.
      dynamic "env" {
        for_each = {
          LIVE_TTS_ENGINE = "cuda"
          LIVE_TTS_MODEL  = lookup(local.model_dir, var.live_tts_model, var.live_tts_model)
          LIVE_TTS_CHUNK  = "4"
          WHISPER_MODEL   = lookup(local.model_dir, "mobiuslabsgmbh/faster-whisper-large-v3-turbo", "large-v3-turbo")
          KOKORO_DEVICE   = "cuda"
          # O que não está no bucket (Kokoro, pequeno) vai para o disco do contêiner.
          HF_HOME     = "/tmp/hf"
          WARM_MODELS = "speak,transcribe,live" # a entrevista começa falando: Kokoro (segundos) antes do Qwen3 (~2 min)
        }
        content {
          name  = env.key
          value = env.value
        }
      }
      env {
        name = "INFERENCE_TOKEN"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.generated["inference-token"].secret_id
            version = "latest"
          }
        }
      }
      startup_probe {
        http_get {
          path = "/health"
        }
        period_seconds    = 10
        failure_threshold = 30
      }
    }
  }

  depends_on = [google_secret_manager_secret_iam_member.gpu_secrets, google_storage_bucket_iam_member.gpu_reads]
}

resource "google_cloud_run_v2_service_iam_member" "gpu_public" {
  for_each = merge(
    local.llm_on_gpu ? { llm = google_cloud_run_v2_service.llm[0].name } : {},
    local.inference_on_cloudrun ? { inference = google_cloud_run_v2_service.inference[0].name } : {},
  )
  name     = each.value
  location = var.gpu_region
  role     = "roles/run.invoker"
  member   = "allUsers"
}
