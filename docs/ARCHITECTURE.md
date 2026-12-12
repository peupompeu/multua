# Arquitetura do Multua (v0.1)

## Visão geral

```
 App Flutter ──┐                       ┌── Claude (Messages API)
               ├── HTTPS ──> API Rust ─┼── Postgres (Cloud SQL)
 Backoffice ───┘     (Cloud Run)       ├── Provedores de mídia (voz, imagem, vídeo)  [a definir]
                                       └── Canais: WhatsApp, Gmail, Chat, Teams, Slack, Meet  [adaptadores a fazer]
```

## Fluxo principal (funcionando nesta versão)

1. A pessoa cria a conta (email e senha) e o clone (nome, bio e um questionário curto).
2. Cola exemplos reais de mensagens dela (amostras).
3. **Treinar**: a API manda questionário e amostras para o Claude, que devolve uma *persona* estruturada (tom, formalidade, vocabulário, bordões, assuntos, exemplos de respostas) via structured outputs.
4. **Conversar**: cada resposta do clone usa a persona como prompt de sistema e chega ao app em streaming (SSE).

## Decisões

| Tema | Decisão | Por quê |
|---|---|---|
| Backend | Rust (Axum + SQLx) | Pedido do Pedro. SQLx com consultas em runtime, migrações embutidas no binário. |
| LLM | Claude Opus 5.5 (`claude-opus-5-5`), API version `2026-10-21` | Modelo mais recente da linha Opus. Não há SDK oficial em Rust, então a API usa a REST direto (`api/src/claude.rs`). |
| Recusas do modelo | `fallbacks: "default"` (beta `server-side-fallback-2026-07-01`) | Se o modelo recusar, a própria API tenta outro modelo na mesma chamada. |
| Esforço | `high` no treino da persona, `medium` no chat | Treino roda pouco e precisa de qualidade; chat precisa de latência. Ajustável. |
| Auth | Email + senha (Argon2), token Bearer opaco com hash SHA-256 no banco, 30 dias | Simples para app e backoffice. Login social (Google, Apple) entra depois. |
| Um clone por pessoa | `clones.owner_id` único | O clone representa o dono da conta. |
| App | Flutter, tema monocromático (preto, linhas finas, formas brancas) | Pedido do Pedro, com a linguagem visual do vídeo de referência. |
| Backoffice | React + Vite, sem framework de rotas | Painel interno simples; rotas `/admin/*` exigem papel `admin`. |
| Infra | GCP: Cloud Run (3 serviços), Cloud SQL Postgres 16, Secret Manager, Artifact Registry | Serverless, escala a zero em dev, sem VPC na v0.1 (conector do Cloud SQL via IAM). |

## Consentimento e segurança (voz, imagem e vídeo)

Gerar mídia sintética de uma pessoa real tem risco alto de abuso (deepfake, fraude). A v0.1 já trava isso no backend (`api/src/media.rs`):

- **Só o dono gera mídia do próprio clone.**
- **Identidade verificada**: a pessoa envia a verificação e um admin aprova no backoffice. Depois trocamos por um provedor de KYC com prova de vida (ex.: comparação de selfie com documento).
- **Consentimento explícito por modalidade** (voz, imagem, vídeo), com versão dos termos, revogável a qualquer momento. Se os termos mudam, o consentimento antigo deixa de valer.
- **Auditoria** de toda ação sensível (consentimentos, verificações, pedidos e bloqueios de mídia, ações de admin).
- Toda mídia gerada deve levar marca de conteúdo sintético (C2PA ou marca d'água) quando os provedores forem integrados.

No chat, o clone fala em primeira pessoa como a pessoa, mas, se alguém perguntar com sinceridade se está falando com uma IA, ele diz que é o clone digital. Nos canais, o padrão é **rascunho**: o clone sugere a resposta e a pessoa aprova; responder sozinho é uma opção por canal.

## Suposições desta versão (para confirmar)

- Um clone por conta; o clone fala só em nome do dono.
- Verificação de identidade manual pelo backoffice até escolhermos um provedor de KYC.
- Nenhum provedor de voz, imagem ou vídeo configurado ainda: os pedidos passam pela política e ficam registrados como "provedor não configurado".
- Canais aparecem no app e registram o interesse, mas os adaptadores (OAuth e webhooks) ainda não estão implementados.
- WhatsApp só pela API oficial (WhatsApp Business Platform, número dedicado); não há API oficial para o WhatsApp pessoal.
- Região GCP `southamerica-east1` (São Paulo).

## Próximos passos sugeridos

1. Escolher provedores de mídia (voz: clonagem com amostra verificada; imagem e vídeo: modelo com referência facial) e implementar `MediaProvider`.
2. Primeiro canal real: Gmail (OAuth, ler e criar rascunhos) ou Slack (Events API), com fila de aprovação no app.
3. Importação de amostras a partir dos canais conectados (com seleção pela pessoa).
4. Upload de documento e selfie para a verificação, e provedor de KYC.
5. Login social e recuperação de senha.
6. CI (GitHub Actions) com testes e deploy via Cloud Build.
