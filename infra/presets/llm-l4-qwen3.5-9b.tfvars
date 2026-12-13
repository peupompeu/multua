# Modelo de texto pequeno numa L4, que escala a zero: o mesmo Qwen 3.5 9B do Mac.
# Sobe em poucos minutos (o login acorda a GPU antes da ligação) e custa só enquanto usado.
#   deploy: cp infra/presets/llm-l4-qwen3.5-9b.tfvars infra/dev.tfvars && deploy/cloud.sh
llm_gpu              = "nvidia-l4"
llm_hf_model         = "Qwen/Qwen3.5-9B"
llm_image            = "vllm/vllm-openai:latest"
llm_tool_parser      = "qwen3_coder"
llm_reasoning_parser = "qwen3"
llm_max_model_len    = 32768
# Pesos em bf16 (~18 GB) quantizados para FP8 na subida: sobra memória para o cache.
llm_extra_args = ["--quantization", "fp8", "--max-cudagraph-capture-size", "64"]
models_to_prefetch = [
  "Qwen/Qwen3.5-9B",
  "Qwen/Qwen3-TTS-12Hz-1.7B-Base",
  "mobiuslabsgmbh/faster-whisper-large-v3-turbo",
]
