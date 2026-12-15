# Configuração do ambiente dev, versionada para o deploy automático (GitHub Actions) e o
# deploy/cloud.sh usarem a mesma. Nada de segredo aqui: segredos ficam no Secret Manager.
# Um infra/dev.tfvars local (fora do git) ainda é lido depois deste e vence.

# Texto pelo Vertex AI: Gemma 4 26B A4B (igual a presets/llm-vertex-gemma4.tfvars).
llm_vertex_model    = "google/gemma-4-26b-a4b-it-maas"
llm_vertex_location = "global"

# Voz e transcrição na L4 da inferência.
models_to_prefetch = ["Qwen/Qwen3-TTS-12Hz-1.7B-Base", "mobiuslabsgmbh/faster-whisper-large-v3-turbo"]

# Fornecedor da inferência (infra/inference.tf). Para usar o Modal: grave o token do Modal no
# Secret Manager (veja deploy/cloud.sh) e troque para "modal". Volta ao Cloud Run com "cloudrun".
inference_provider = "modal"
# modal_gpu               = "L4"
# modal_scaledown_seconds = 60
