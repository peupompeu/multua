variable "project_id" {
  description = "Projeto GCP onde o Multua roda"
  type        = string
}

variable "region" {
  description = "Região GCP"
  type        = string
  default     = "southamerica-east1"
}

variable "environment" {
  description = "Nome do ambiente (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "api_image" {
  description = "Imagem da API (Artifact Registry). Na primeira aplicação pode ficar com a imagem de exemplo."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "backoffice_image" {
  description = "Imagem do backoffice (nginx com o build do React)"
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "webapp_image" {
  description = "Imagem do app Flutter para web (nginx com o build web)"
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "database" {
  description = "neon (Postgres serverless que desliga sem uso, padrão) ou cloudsql (Cloud SQL ligado 24 h)"
  type        = string
  default     = "neon"
  validation {
    condition     = contains(["neon", "cloudsql"], var.database)
    error_message = "Use neon ou cloudsql."
  }
}

variable "neon_org_id" {
  description = "Organização da Neon (org-...). Vazio = a organização padrão da chave."
  type        = string
  default     = ""
}

variable "neon_region" {
  description = "Região da Neon. aws-sa-east-1 (São Paulo) fica perto do Cloud Run em southamerica-east1."
  type        = string
  default     = "aws-sa-east-1"
}

variable "neon_max_cu" {
  description = "Teto do autoscaling da Neon em CU (1 CU = 1 vCPU e 4 GB)"
  type        = number
  default     = 1
}

variable "neon_suspend_seconds" {
  description = "Segundos sem conexão até a Neon desligar. null = padrão do plano (300). Nos planos pagos aceita 60 ou mais."
  type        = number
  default     = null
}

variable "database_url_version" {
  description = "Aumente para regravar a URL do banco no Secret Manager (ex.: depois de trocar a senha na Neon)"
  type        = number
  default     = 1
}

variable "db_tier" {
  description = "Máquina do Cloud SQL (só com database = cloudsql)"
  type        = string
  default     = "db-custom-1-3840"
}

variable "db_high_availability" {
  description = "Cloud SQL regional (alta disponibilidade, só com database = cloudsql)"
  type        = bool
  default     = false
}

variable "admin_email" {
  description = "Email do primeiro administrador do backoffice"
  type        = string
}

variable "claude_model" {
  description = "Modelo Claude usado pelo clone"
  type        = string
  default     = "claude-opus-5-5"
}

variable "api_min_instances" {
  description = "Instâncias mínimas da API (0 permite escalar a zero)"
  type        = number
  default     = 0
}

variable "api_max_instances" {
  type    = number
  default = 10
}

variable "extra_cors_origins" {
  description = "Origens extras liberadas no CORS da API (ex.: domínios próprios)"
  type        = list(string)
  default     = []
}

# Modelos -----------------------------------------------------------------

variable "llm_provider" {
  description = "open_source (Qwen via vLLM, padrão) ou claude"
  type        = string
  default     = "open_source"
  validation {
    condition     = contains(["open_source", "claude"], var.llm_provider)
    error_message = "Use open_source ou claude."
  }
}

variable "enable_gpu" {
  description = "Cria os serviços com GPU (vLLM com Qwen e inferência de voz, imagem e vídeo). Tem custo por hora enquanto houver instância ativa."
  type        = bool
  default     = false
}

variable "gpu_region" {
  description = "Região dos serviços com GPU. southamerica-east1 não tem GPU no Cloud Run; us-central1 tem L4 e RTX PRO 6000."
  type        = string
  default     = "us-central1"
}

variable "llm_hf_model" {
  description = "Modelo servido pelo vLLM"
  type        = string
  default     = "Qwen/Qwen4-35B-A3B-FP8"
}

variable "llm_gpu" {
  description = "GPU do vLLM. O Qwen4 35B-A3B em FP8 usa ~40 GB de pesos na GPU (mais o cache): RTX PRO 6000 (96 GB)."
  type        = string
  default     = "nvidia-rtx-pro-6000"
}

variable "llm_image" {
  description = "Imagem do vLLM. O Qwen4 pede vLLM 0.36+ (ainda em nightly); a imagem qwen4 já traz o suporte."
  type        = string
  default     = "vllm/vllm-openai:qwen4"
}

variable "llm_vertex_model" {
  description = "Modelo aberto gerenciado do Vertex AI (pago por token, sem GPU nossa), ex.: google/gemma-4-26b-a4b-it-maas. Vazio = vLLM na nossa GPU."
  type        = string
  default     = ""
}

variable "llm_vertex_location" {
  description = "Local do endpoint do Vertex (global ou uma região que tenha o modelo)"
  type        = string
  default     = "global"
}

variable "llm_tool_parser" {
  description = "--tool-call-parser do vLLM (qwen4 para o Qwen4, qwen3_coder para o Qwen3.5)"
  type        = string
  default     = "qwen4"
}

variable "llm_reasoning_parser" {
  description = "--reasoning-parser do vLLM (qwen4 ou qwen3)"
  type        = string
  default     = "qwen4"
}

variable "llm_max_model_len" {
  description = "Contexto máximo do vLLM. Numa L4 (24 GB) use 32768."
  type        = number
  default     = 65536
}

variable "llm_extra_args" {
  description = "Argumentos extras do vLLM (ex.: [\"--quantization\", \"fp8\"] para quantizar na subida)"
  type        = list(string)
  default     = []
}

variable "llm_base_url" {
  description = "Servidor compatível com OpenAI usado quando enable_gpu = false (ex.: um vLLM seu). Vazio = sem modelo de texto."
  type        = string
  default     = ""
}

variable "inference_image" {
  description = "Imagem do serviço de inferência (inference/Dockerfile)"
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "inference_provider" {
  description = "Onde roda a inferência (voz e transcrição): cloudrun (L4 no Cloud Run, precisa de enable_gpu), modal (Modal, ver inference/modal_app.py) ou url (um servidor seu em inference_url)."
  type        = string
  default     = "cloudrun"
  validation {
    condition     = contains(["cloudrun", "modal", "url"], var.inference_provider)
    error_message = "Use cloudrun, modal ou url."
  }
}

variable "inference_url" {
  description = "URL da inferência quando inference_provider não é cloudrun. Com modal, o deploy/cloud.sh preenche com a URL que o modal deploy devolve."
  type        = string
  default     = ""
}

variable "modal_gpu" {
  description = "GPU no Modal (L4, A10, L40S...). Lida pelo deploy/cloud.sh."
  type        = string
  default     = "L4"
}

variable "modal_scaledown_seconds" {
  description = "Segundos parada até o Modal desligar a GPU (mínimo 2). Lido pelo deploy/cloud.sh."
  type        = number
  default     = 60
}

variable "inference_cpu" {
  description = "CPUs da instância de inferência (L4). Mínimo 4; o custo conta o tempo ocioso também."
  type        = string
  default     = "4"
}

variable "inference_memory" {
  description = "Memória da instância de inferência (L4). Mínimo 16Gi."
  type        = string
  default     = "16Gi"
}

variable "live_tts_model" {
  description = "Voz clonada da ligação na GPU. O 1.7B copia melhor a entonação; o 0.6B responde um pouco antes."
  type        = string
  default     = "Qwen/Qwen3-TTS-12Hz-1.7B-Base"
}

variable "models_to_prefetch" {
  description = "Repositórios do Hugging Face que o job de prefetch copia para o bucket de modelos. O modelo do vLLM (llm_hf_model) entra sozinho quando o texto roda na nossa GPU."
  type        = list(string)
  default = [
    "Qwen/Qwen3-TTS-12Hz-1.7B-Base",
    "mobiuslabsgmbh/faster-whisper-large-v3-turbo",
  ]
}

variable "gpu_max_instances" {
  description = "Máximo de instâncias por serviço com GPU (limitado pela cota de GPU do projeto)"
  type        = number
  default     = 1
}

# Conectores --------------------------------------------------------------

variable "slack_client_id" {
  type    = string
  default = ""
}

variable "google_client_id" {
  type    = string
  default = ""
}

variable "microsoft_client_id" {
  type    = string
  default = ""
}

variable "microsoft_tenant" {
  type    = string
  default = "common"
}

# Orçamento ---------------------------------------------------------------

variable "budget_alert" {
  description = "Orçamento mensal: emails a 50%, 90% e 100% deste valor. 0 desliga orçamento e bloqueio."
  type        = number
  default     = 100
}

variable "budget_block" {
  description = "Gasto do mês em que todos os serviços do Cloud Run são parados (escala manual 0)"
  type        = number
  default     = 120
}

variable "budget_currency" {
  description = "Moeda da conta de faturamento (BRL, USD...)"
  type        = string
  default     = "BRL"
}

variable "email_from" {
  description = "Remetente dos emails (Resend). Use um endereço de um domínio verificado no Resend, ex.: \"Multua <conta@seudominio.com>\". O padrão onboarding@resend.dev só entrega para o email da própria conta do Resend."
  type        = string
  default     = "Multua <conta@mail.multua.com>"
}
