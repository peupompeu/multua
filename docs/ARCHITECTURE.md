# Arquitetura do Multua (v0.2)

## Visão geral

```
 App macOS (Flutter) ──┐                        ┌── LLM: vLLM com Qwen 3.6 (GPU) ou Claude (opcional)
   └─ modo local: Ollama/MLX no Mac             ├── Inferência (GPU): Qwen3-TTS, FLUX.2 klein, MuseTalk, Whisper
                       ├── HTTPS ──> API Rust ──┼── Postgres (Cloud SQL)
 Backoffice (React) ───┘     (Cloud Run)        └── Canais: Slack e WhatsApp (webhook), Gmail, Google Chat,
                                                    Teams e Meet (polling); tokens no cofre AES-256-GCM
```

## Fluxo principal (funcionando nesta versão)

1. A pessoa cria a conta (email e senha) e o clone (nome, bio e um questionário curto).
2. Cola exemplos reais de mensagens dela (amostras).
3. **Treinar**: a API manda questionário e amostras para o modelo de texto, que devolve uma *persona* estruturada (tom, formalidade, vocabulário, bordões, assuntos, exemplos de respostas) com saída em JSON Schema.
4. **Conversar**: cada resposta do clone usa a persona como prompt de sistema e chega ao app em streaming (SSE). No modo local o app busca o prompt (`GET /clone/system-prompt`) e conversa direto com o modelo do Mac.
5. **Canais**: mensagens que chegam viram rascunhos na fila de **Aprovações**; a pessoa edita, envia ou descarta. Canal no modo automático responde sozinho. O Meet não responde: aprende com as transcrições das reuniões.
6. **Estúdio**: com identidade verificada e consentimento, a pessoa envia amostra de voz e fotos e pede voz, imagem ou vídeo. Os pedidos viram jobs assíncronos no serviço de inferência e o arquivo sai marcado como sintético.

## Decisões

| Tema | Decisão | Por quê |
|---|---|---|
| Backend | Rust (Axum + SQLx) | Pedido do Pedro. SQLx com consultas em runtime, migrações embutidas no binário. |
| LLM | Open source por padrão: Qwen 3.6 35B-A3B (Apache 2.0) via API compatível com OpenAI (vLLM na GPU, Ollama/MLX no Mac). Claude Opus 5.5 opcional com `LLM_PROVIDER=claude` | Decisão do Pedro: o máximo possível com modelos abertos na nossa infra e no Mac. O mesmo código fala com vLLM, Ollama e LM Studio (`api/src/llm.rs`). |
| Voz | Qwen3-TTS 12Hz 1.7B Base (Apache 2.0) | Clona a voz com poucos segundos de amostra e fala português. |
| Imagem | FLUX.2 klein 4B (Apache 2.0) | Aceita foto de referência e cabe numa L4. A versão 9B e o FLUX.1 dev têm licença não comercial. |
| Vídeo | MuseTalk 1.5 (MIT) para sincronia labial sobre a foto, com a voz do Qwen3-TTS | Roda em tempo real numa GPU. Sem GPU, sai a foto parada com a voz. |
| Transcrição | Whisper large-v3-turbo via faster-whisper (MIT) | Transcreve a amostra de voz para melhorar a clonagem. |
| Evitados | XTTS-v2, F5-TTS, Wav2Lip, FLUX.1 dev | Licenças não comerciais. |
| GPU | Cloud Run com GPU em `us-central1` (L4 para inferência, RTX PRO 6000 para o LLM), escala a zero, opcional (`enable_gpu`) | `southamerica-east1` não tem GPU no Cloud Run. |
| Conectores | OAuth do usuário (Slack, Google, Microsoft), API oficial do WhatsApp Business, tokens cifrados com AES-256-GCM | Cada pessoa conecta as próprias contas; o servidor nunca guarda token em texto puro. |
| Auth | Email + senha (Argon2), token Bearer opaco com hash SHA-256 no banco, 30 dias | Simples para app e backoffice. Login social (Google, Apple) entra depois. |
| Um clone por pessoa | `clones.owner_id` único | O clone representa o dono da conta. |
| App | Flutter, primeira versão para macOS. Tema monocromático (preto, linhas finas, formas brancas) com a "presença" animada do clone, barra lateral por intenção (o clone, no mundo, você) | Pedido do Pedro: linguagem do vídeo de referência, com mais personalidade, animação e hierarquia. |
| Backoffice | React + Vite, sem framework de rotas | Painel interno simples; rotas `/admin/*` exigem papel `admin`. |
| Infra | GCP: Cloud Run (3 serviços), Cloud SQL Postgres 16, Secret Manager, Artifact Registry | Serverless, escala a zero em dev, sem VPC na v0.1 (conector do Cloud SQL via IAM). |

## Consentimento e segurança (voz, imagem e vídeo)

Gerar mídia sintética de uma pessoa real tem risco alto de abuso (deepfake, fraude). A v0.1 já trava isso no backend (`api/src/media.rs`):

- **Só o dono gera mídia do próprio clone.**
- **Identidade verificada**: a pessoa envia a verificação e um admin aprova no backoffice. Depois trocamos por um provedor de KYC com prova de vida (ex.: comparação de selfie com documento).
- **Consentimento explícito por modalidade** (voz, imagem, vídeo), com versão dos termos, revogável a qualquer momento. Se os termos mudam, o consentimento antigo deixa de valer.
- **Auditoria** de toda ação sensível (consentimentos, verificações, pedidos e bloqueios de mídia, ações de admin).
- Toda mídia gerada sai com metadado de conteúdo sintético e o id do clone (PNG tEXt, WAV LIST/INFO, comentário no MP4). Assinatura C2PA completa é o próximo passo.

No chat, o clone fala em primeira pessoa como a pessoa, mas, se alguém perguntar com sinceridade se está falando com uma IA, ele diz que é o clone digital. Nos canais, o padrão é **rascunho**: o clone sugere a resposta e a pessoa aprova; responder sozinho é uma opção por canal.

## Suposições desta versão (para confirmar)

- Um clone por conta; o clone fala só em nome do dono.
- Verificação de identidade manual pelo backoffice até escolhermos um provedor de KYC.
- Os conectores foram testados com webhooks assinados e mocks; falta testar com apps OAuth reais de Slack, Google e Microsoft (precisam ser criados e aprovados por cada plataforma).
- Mídia gerada fica no Postgres (bytea) nesta versão; mover para Cloud Storage quando crescer.
- WhatsApp só pela API oficial (WhatsApp Business Platform, número dedicado); não há API oficial para o WhatsApp pessoal.
- Região GCP `southamerica-east1` (São Paulo).

## Próximos passos sugeridos

1. Criar os apps OAuth (Slack, Google, Microsoft) e o número do WhatsApp Business e testar cada canal de ponta a ponta.
2. Assinar o app macOS (Developer ID) e distribuir; avaliar rodar voz e transcrição localmente com MLX.
3. Importação de amostras a partir dos canais conectados (com seleção pela pessoa).
4. Upload de documento e selfie para a verificação, e provedor de KYC.
5. Login social e recuperação de senha.
6. CI (GitHub Actions) com testes e deploy via Cloud Build.
