# Multua

Plataforma para cada pessoa criar o seu clone digital: um agente que conversa no estilo dela e, com consentimento e identidade verificada, fala com a voz dela e gera imagens e vídeos dela. O clone se conecta aos canais da pessoa (WhatsApp, email, Google Chat, Teams, Slack, Google Meet).

## Monorepo

| Pasta | O que é | Stack |
|---|---|---|
| `api/` | Backend | Rust, Axum, SQLx, Postgres, Claude (API REST) |
| `app/` | App do usuário final (Android, iOS, web) | Flutter |
| `backoffice/` | Painel de administração da plataforma | React + Vite (SPA) |
| `infra/` | Infraestrutura no GCP | Terraform (Cloud Run, Cloud SQL, Secret Manager, Artifact Registry) |
| `docs/` | Arquitetura e decisões | |

Veja [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) para o desenho completo e [infra/README.md](infra/README.md) para o deploy.

## Rodando localmente

Pré-requisitos: Rust 1.85+, Node 22+, Flutter 3.50+, Docker (para o Postgres).

```bash
# 1. Banco
docker compose up -d db

# 2. API (porta 8787)
cd api
cp .env.example .env        # preencha ANTHROPIC_API_KEY e a senha do admin
cargo run                   # aplica as migrações e cria o admin inicial

# 3. Backoffice (porta 5173)
cd backoffice
cp .env.example .env
npm install && npm run dev

# 4. App Flutter
cd app
flutter run -d chrome --dart-define=API_URL=http://localhost:8787
# emulador Android: --dart-define=API_URL=http://10.0.2.2:8787
```

## Testes

```bash
cd api && cargo test && cargo clippy
cd app && flutter analyze && flutter test
cd backoffice && npm run build
```
