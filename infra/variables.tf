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

variable "db_tier" {
  description = "Máquina do Cloud SQL"
  type        = string
  default     = "db-custom-1-3840"
}

variable "db_high_availability" {
  description = "Cloud SQL regional (alta disponibilidade). Recomendado em prod."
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
