# Texto pelo Vertex AI: Gemma 4 26B A4B (aberto, gerenciado, pago por token).
# Sem GPU nossa para texto: sem partida a frio e custo zero sem uso. A voz e a
# transcrição continuam na L4 da inferência.
llm_vertex_model    = "google/gemma-4-26b-a4b-it-maas"
llm_vertex_location = "global"
models_to_prefetch = [
  "Qwen/Qwen3-TTS-12Hz-1.7B-Base",
  "mobiuslabsgmbh/faster-whisper-large-v3-turbo",
]
