# Multua

Plataforma para cada pessoa criar o seu clone digital: um agente que conversa no estilo dela e, com consentimento e identidade verificada, fala com a voz dela e gera imagens e vídeos dela. O clone se conecta aos canais da pessoa (WhatsApp, Gmail, Google Chat, Teams, Slack, Google Meet) e prepara respostas para ela aprovar.

Modelos open source por padrão (Qwen4 no servidor e Qwen 3.5 9B no Mac, Qwen3-TTS, FLUX.2 klein, MuseTalk, Whisper), rodando na nossa infraestrutura ou, no caso do texto, no próprio Mac. Claude é opcional (`LLM_PROVIDER=claude`).

## Monorepo

| Pasta | O que é | Stack |
|---|---|---|
| `api/` | Backend, conectores dos canais | Rust, Axum, SQLx, Postgres |
| `inference/` | Voz, imagem, vídeo e transcrição com modelos abertos | Python, FastAPI, PyTorch |
| `app/` | App do usuário final, primeira versão para macOS | Flutter |
| `backoffice/` | Painel de administração da plataforma | React + Vite (SPA) |
| `infra/` | Infraestrutura no GCP | Terraform (Cloud Run com e sem GPU, Postgres Neon ou Cloud SQL, Secret Manager, Artifact Registry), tudo escala a zero |
| `docs/` | Arquitetura e decisões | |

Veja [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) para o desenho completo e [infra/README.md](infra/README.md) para o deploy.

## Rodando localmente

Pré-requisitos: Rust 1.85+, Node 22+, Flutter 3.50+, Python 3.11+, Docker.

```bash
# 1. Banco, LLM (Ollama) e inferência em modo stub
docker compose up -d
docker compose exec ollama ollama pull qwen3.5:9b

# 2. API (porta 8787)
cd api
cp .env.example .env        # TOKEN_ENCRYPTION_KEY: openssl rand -base64 32
cargo run                   # aplica as migrações e cria o admin inicial

# 3. Backoffice (porta 5173)
cd backoffice
cp .env.example .env
npm install && npm run dev

# 4. App (Mac)
cd app
flutter run -d macos --dart-define=API_URL=http://localhost:8787
```

No app do Mac o modelo de texto vem ligado em "Neste Mac" e se instala sozinho: na primeira abertura o app baixa o `llama-server` da release oficial do llama.cpp e o Qwen 3.5 em GGUF (9B com 12 GB de memória ou mais, 4B abaixo disso), confere o SHA-256 publicado pelo GitHub e pelo Hugging Face, guarda tudo em `~/Library/Application Support/<bundle>/llm`, sobe o servidor em `127.0.0.1:11435` e o desliga quando o app fecha. O download pausa e retoma de onde parou. Em **Ajustes** dá para trocar para a nuvem ou para um servidor próprio (Ollama, LM Studio, `mlx_lm.server`).

## Testes

```bash
cd api && cargo test && cargo clippy
cd inference && pip install -e '.[dev]' && pytest
cd app && flutter analyze && flutter test
cd backoffice && npm run build
cd infra && terraform validate
```
