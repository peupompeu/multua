# Fornecedor da inferência (voz clonada, voz do Multua, transcrição, rostos).
#
# A API só conhece INFERENCE_URL e INFERENCE_TOKEN; quem serve atrás disso é escolhido aqui
# por inference_provider:
#
# - cloudrun: L4 no Cloud Run (gpu.tf). Tudo no Google, mas cobra a instância inteira,
#   inclusive até ~15 min ociosa, e cada partida a frio carrega a voz do zero (~2 min).
# - modal: o mesmo contêiner (inference/Dockerfile) no Modal, com snapshot da memória da
#   GPU já com os modelos carregados (inference/modal_app.py). Liga em segundos e desliga
#   após modal_scaledown_seconds parado. O deploy/cloud.sh faz o `modal deploy` e passa a
#   URL em inference_url. O gasto do Modal não entra no orçamento do Google (budget.tf):
#   defina um limite em modal.com > Settings > Usage and billing.
# - url: um servidor de inferência seu, em inference_url.
#
# Para trocar: mude inference_provider em envs/<env>.tfvars e rode o deploy.

locals {
  inference_on_cloudrun = var.enable_gpu && var.inference_provider == "cloudrun"
  modal_on              = var.inference_provider == "modal"
}

# Credenciais do Modal (modal.com > Settings > API tokens). O Terraform cria os segredos,
# nunca as versões. Grave com:
#   printf '%s' ak-... | gcloud secrets versions add multua-<env>-modal-token-id --data-file=-
#   printf '%s' as-... | gcloud secrets versions add multua-<env>-modal-token-secret --data-file=-
resource "google_secret_manager_secret" "modal" {
  for_each  = local.modal_on ? toset(["modal-token-id", "modal-token-secret"]) : toset([])
  secret_id = "${local.name}-${each.key}"
  labels    = local.labels
  replication {
    auto {}
  }
  depends_on = [google_project_service.services]
}
