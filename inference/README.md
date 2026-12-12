# Inferência open source

Serviço HTTP que a API chama para gerar mídia da pessoa. Só aceita pedidos com
`Authorization: Bearer $INFERENCE_TOKEN`.

| Rota | Modelo | Licença |
|---|---|---|
| `POST /v1/voice` | Qwen3-TTS 12Hz 1.7B Base (clonagem por amostra) | Apache 2.0 |
| `POST /v1/image` | FLUX.2 klein 4B (com foto de referência) | Apache 2.0 |
| `POST /v1/video` | Qwen3-TTS + MuseTalk 1.5 (sincronia labial) | Apache 2.0 / MIT |
| `POST /v1/transcribe` | Whisper large-v3-turbo (faster-whisper) | MIT |
| `GET /health` | modalidades disponíveis | |

Toda saída leva metadado de conteúdo sintético com o id do clone (PNG tEXt,
WAV LIST/INFO, comentário no MP4).

## Rodar

```bash
python3 -m venv .venv && . .venv/bin/activate
pip install -e '.[dev]'
uvicorn multua_inference.app:app --port 9100          # backend stub, sem modelos
pytest

pip install -e '.[models]'                            # modelos reais
MULTUA_BACKEND=models uvicorn multua_inference.app:app --port 9100
```

No Mac (Apple Silicon) o backend `models` roda voz e transcrição em MPS/CPU;
imagem precisa de bastante memória unificada (16 GB ou mais) e vídeo com
sincronia labial só com CUDA (no Mac sai foto parada com a voz).

Variáveis: `MULTUA_BACKEND` (stub|models), `INFERENCE_TOKEN`, `TTS_MODEL`,
`IMAGE_MODEL`, `WHISPER_MODEL`, `MUSETALK_DIR`.

## Rostos

- `POST /v1/face/analyze` `{image_b64}`: rostos encontrados, com vetor de 128 dimensões, giro aproximado e tamanho.
- `POST /v1/face/match` `{enrolled, images_b64 (até 32), threshold}`: para cada imagem, quantos rostos, se a pessoa está e se está sozinha.

Usa `face_recognition` com `model="small"` (5 pontos, domínio público). No backend `stub`, a cor média da imagem faz papel de vetor.
