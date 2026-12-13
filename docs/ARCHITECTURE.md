# Arquitetura do Multua (v0.2)

## Visão geral

```
 App macOS (Flutter) ──┐                        ┌── LLM: vLLM com Qwen4 (GPU)   ou Claude (opcional)
   └─ modo local: llama.cpp embutido no Mac      ├── Inferência (GPU): Qwen3-TTS, FLUX.2 klein, MuseTalk, Whisper
                       ├── HTTPS ──> API Rust ──┼── Postgres (Neon)     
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
| LLM | Open source por padrão: Qwen4 35B-A3B FP8 (Apache 2.0, dez/2026) no vLLM da GPU; no Mac, Qwen 3.5 9B Q4_K_M (~6 GB, cabe em 24 GB de RAM) que o app baixa e roda sozinho com o `llama-server` do llama.cpp (MIT), conferindo o SHA-256; Ollama/MLX continuam como opção. API compatível com OpenAI. Claude Opus 5.5 opcional com `LLM_PROVIDER=claude` | Decisão do Pedro: o máximo possível com modelos abertos na nossa infra e no Mac. O mesmo código fala com vLLM, Ollama e LM Studio (`api/src/llm.rs`). |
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
| Infra | GCP: Cloud Run (API, backoffice, webapp e GPU), Postgres serverless na Neon (ou Cloud SQL), Secret Manager, Artifact Registry | Tudo escala a zero sem uso; a API acorda a GPU no login para esconder a partida a frio. Cloud SQL fica como opção para prod com uso contínuo. |

## Aprendizado passivo (v0.3)

A pessoa não escreve nada para o clone. Ela liga fontes na tela Aprender e o clone absorve sozinho:

| Grupo | Fonte | Onde roda | Como |
|---|---|---|---|
| Escrita | Gmail enviados | servidor | `in:sent`, 6 meses na primeira vez (até 500), depois só os novos |
| Escrita | Outlook enviados | servidor | Graph `sentitems` (escopo `Mail.Read`) |
| Escrita | Slack, Teams, Google Chat | servidor | só mensagens da própria pessoa nas DMs |
| Escrita | WhatsApp, iMessage | Mac | lê `ChatStorage.sqlite` e `chat.db` (cópia temporária, só leitura), só `is_from_me`; importa em lote por `/clone/sources/{id}/import` |
| Fala | Meet | servidor | só as falas da pessoa nas transcrições |
| Fala | Leitura guiada | Mac | 12 frases foneticamente variadas; a transcrição precisa bater com a frase |
| Fala | Ligações | Mac | grava só o microfone, trechos de 60 s, transcritos; ficam as 30 gravações mais recentes |
| Rosto | Escaneamento | Mac | 8 poses girando a cabeça, cada quadro precisa ter um só rosto, todos da mesma pessoa |
| Rosto | Fotos | Mac | miniaturas de 640 px da biblioteca de Fotos (a do iPhone via iCloud); ficam só fotos com a pessoa sozinha, até 60 |

Regras:
- Fontes de canal ligam por padrão quando o canal é conectado (dá para desligar). Fontes do Mac e biométricas exigem aceite explícito, registrado em `absorption_sources` e na auditoria.
- O que o próprio clone enviou por um canal nunca vira amostra (comparado com as mensagens `role = clone`).
- Mensagens recebidas não são lidas; códigos de verificação, links soltos e textos curtos demais são descartados.
- Esquecer uma fonte apaga tudo que ela trouxe e desliga a fonte.
- Retreino automático: o servidor checa a cada 10 min e retreina com 10 amostras novas (primeira vez) ou 25 (depois).
- Rosto: `face_recognition` (MIT) com o modelo de 5 pontos do dlib, de domínio público. O de 68 pontos não é usado (treinado com dados de uso não comercial).
- O app do Mac roda fora do sandbox para ler o WhatsApp e o Mensagens: distribuição com Developer ID e notarização, não App Store. O Mensagens pode pedir Acesso Total ao Disco. No iPhone não é possível gravar ligações nem ler o WhatsApp de outro app.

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


## Letra à mão

Fonte "Letra à mão" em Aprender (consentimento próprio, roda no Mac): a pessoa envia fotos de páginas escritas por ela com o texto copiado (mesmas quebras de linha), marcadas como texto corrido ou letras soltas, e opcionalmente fotos de papel em branco. No Estúdio, a modalidade "Letra" (consentimento `handwriting`) escreve um texto com acabamento limpo, papel, foto ou digitalização em A4, A5 ou carta.

O motor (`inference/multua_inference/handwriting`) é visão computacional clássica, sem modelo treinado de terceiros: corrige a luz, separa linhas, palavras e letras, mede inclinação, espessura, espaçamentos e margens, monta cada palavra com o maior trecho real disponível, varia cada uso, redesenha o traço com uma só caneta e diagrama com ondulação e deriva de margem. Cada geração guarda um relatório (caracteres improvisados, amostras escassas) e a comparação lado a lado com a amostra. A API recusa textos que sejam só o nome da pessoa ou peçam assinatura/rubrica.


## Conversa de apresentação (onboarding por voz)

O onboarding é um papo falado de sete respostas. O app do Mac fala com a voz do Multua (Kokoro) e ouve com o Whisper rodando no próprio Mac (`mlx-whisper`, whisper-large-v3-turbo, via `POST /speech/transcribe`): o microfone grava cru, a cada segundo o trecho até ali é transcrito para mostrar o parcial, e a vez termina depois de 1,7 s de silêncio. A leitura guiada e a ligação ao vivo usam o mesmo caminho; o reconhecimento do macOS não é mais usado. No navegador, a conversa é por texto.

### Voz de referência limpa

O Qwen3-TTS copia tudo que está na referência, inclusive o chiado do microfone. Antes de virar referência, cada trecho passa por `clean.py`: DeepFilterNet (MIT/Apache-2.0) quando instalado, senão noisereduce (MIT); `VOICE_CLEAN=0` desliga. `/health` mostra o motor em `live.clean`.

API: `POST /clone/interview/start` cria o clone ainda sem `onboarded_at` e liga a fonte `interview` com o aceite; `POST /clone/interview/turn` guarda a resposta como amostra de fala e o áudio como referência de voz (as 20 mais recentes) e pede ao modelo de texto a próxima fala (com pergunta de reserva se ele falhar); `POST /clone/interview/finish` resume a conversa em bio e questionário, marca `onboarded_at` e treina a persona em segundo plano.

## Autorização única e preparo durante o onboarding

- O onboarding tem uma única autorização de privacidade ("Autorizar e começar"). Ela manda `privacy: true` em `/clone/interview/start`, que numa transação grava o consentimento de voz, imagem, vídeo e letra e liga todas as fontes de aprendizado (as de canal já nascem ligadas quando o canal é conectado). Repetir não duplica consentimentos. No mesmo toque o app pede ao macOS microfone, reconhecimento de fala e fotos.
- Depois, tudo se desliga em Privacidade: "Criar como você" (mídias) e "Aprender com você" (fontes). Desligar é direto; religar pede uma confirmação. Identidade verificada continua obrigatória para gerar voz, imagem e vídeo.
- Nada é baixado na hora de usar: o app começa a instalar o modelo do Mac ao abrir (antes do login) e mostra o progresso discretamente no onboarding; a inferência aquece, na subida, a voz do Multua, a transcrição e a voz clonada (`WARM_MODELS`, padrão `speak,transcribe,voice`; `none` desliga). `/health` mostra o estado de cada uma em `warm`.
- `clones.privacy_consented_at` (migração 0007) marca a autorização única. Com ela, toda fonte sem escolha registrada vale como ligada, inclusive fontes novas. Quem já tinha clone autoriza com um toque em Privacidade (`POST /clone/privacy`).
- A seção "Aprender" do app passou a se chamar "Sua voz".

## Ligação com o próprio clone (voz ao vivo)

- Em Conversar, "Ligar" abre uma ligação: o Mac ouve com o reconhecimento de fala local, o modelo (do Mac ou da nuvem) responde em streaming, cada frase pronta vira áudio na voz clonada (`POST /clone/live/say`) e toca enquanto a próxima é gerada.
- Fim de fala: 0,9 s sem mudança no texto reconhecido. Falar por cima (2 palavras ou mais) interrompe o clone na hora. O microfone usa o cancelamento de eco do macOS (voice processing) e a voz toca pelo mesmo motor de áudio (`LiveBridge` no Swift, canal `multua/live`).
- A inferência guarda a voz por `voice_key` (id da referência): só a primeira frase leva o áudio de referência; se ela não conhece a chave, responde 409 e a API reenvia. Referência preferida: leitura guiada (texto exato), depois a conversa de apresentação.
- Motor da voz ao vivo: no Mac com Apple Silicon, Qwen3-TTS em MLX (`pip install mlx-audio`, `LIVE_TTS_MODEL`, padrão `mlx-community/Qwen3-TTS-12Hz-0.6B-Base-6bit`); fora dele, o motor de voz do backend. Sem a voz da pessoa (falta amostra, identidade ou consentimento) a ligação segue com a voz do Multua e diz por quê.
- Streaming: `POST /clone/live/stream` repassa PCM 16 bits mono em pedaços (`X-Sample-Rate`) vindos de `/v1/live/stream`; o app segura ~0,3 s no começo de cada frase e põe os pedaços na fila do áudio. Medido no MacBook Air M4 (6bit, referência de 6 s): primeiro trecho em ~0,4 s, RTF ~0,5. Com o modelo de texto gerando junto, o RTF passa de 1; por isso a ligação reveza (a resposta curta termina, depois a voz fala). `_overlap` no app liga a sobreposição.
- Falas da ligação: cada turno da pessoa é gravado (mono, com o eco do clone já tirado) e enviado a `POST /clone/live/turn`, que salva o texto como amostra de fala e o áudio como referência de voz da fonte "Ligações" (`calls`), guardando as 300 mais novas (~30 min) para o treino da voz. O que o microfone pega enquanto o clone fala é descartado.
- Referência da voz ao vivo: até 3 trechos somando ~10 s, escolhidos por nota (fala espontânea de ligação ou conversa > leitura; pergunta ou exclamação ajudam; 2 a 8 s; leitura de números perde). A inferência corta silêncios, normaliza e junta os trechos. Referência mais longa deixa a voz mais lenta que a fala no MacBook Air; o 1.7B também não fecha tempo real nele (medido).

### Neste Mac ou na nuvem

No Mac, a pessoa escolhe onde o Multua roda (tela de login e Ajustes): "Neste Mac" usa a API, o banco e os modelos locais (llama-server, MLX, mlx-whisper); "Na nuvem" usa a API em `CLOUD_API_URL` e a GPU de lá. Cada lado tem a sua sessão (`multua_token` e `multua_token_cloud`) e os seus dados. No iPhone e na web é sempre a nuvem. Rodando na nuvem, o modelo de texto do Mac fica desligado.
