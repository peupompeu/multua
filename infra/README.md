# Infra (Terraform, GCP)

Cria, por ambiente: Artifact Registry, banco Postgres (Neon serverless por padrão, ou Cloud SQL), segredos no Secret Manager, contas de serviço e três serviços Cloud Run (`api`, `backoffice`, `webapp`), mais os dois com GPU se `enable_gpu = true`.

## Tudo escala a zero

Sem ninguém usando, nada fica ligado e a conta cai para quase zero (só armazenamento: imagens, segredos e os dados do banco, centavos por mês).

| Peça | Sem uso | Volta em |
|---|---|---|
| API, backoffice, webapp (Cloud Run) | 0 instâncias | ~1 s |
| Banco Neon | desliga 5 min depois da última conexão | algumas centenas de ms |
| Inferência e vLLM com GPU (Cloud Run) | 0 instâncias | 20 a 60 s (contêiner + modelo) |

Para a pessoa não esperar a GPU na primeira ligação, a API acorda a inferência e o modelo de texto em segundo plano no login, no cadastro e quando o app abre (`GET /me`), no máximo uma vez a cada 2 min (`api/src/warmup.rs`). Ao subir, a inferência já carrega os modelos de `WARM_MODELS`.

Ressalvas:

- A GPU cobra enquanto a instância existe, não só durante o pedido. Depois do último uso o Cloud Run ainda a mantém ociosa por alguns minutos (até ~15) antes de desligar.
- A API também escala a zero, então os conectores que dependem de consulta periódica (o worker dentro da API) só rodam enquanto houver uso. Webhooks (Slack, WhatsApp) acordam a API normalmente.
- Em prod com uso contínuo, `api_min_instances = 1` e `database = "cloudsql"` tiram a partida a frio, ao custo de ficarem ligados 24 h.

## Deploy em um comando

```bash
gcloud auth login && gcloud auth application-default login
# Chave da Neon (console.neon.tech > Settings > API keys), uma vez, direto no Secret Manager:
gcloud secrets create multua-dev-neon-api-key --replication-policy=automatic
pbpaste | tr -d '\n' | gcloud secrets versions add multua-dev-neon-api-key --data-file=-
deploy/cloud.sh                  # PROJECT=multua ENVIRONMENT=dev por padrão
```

As variáveis do ambiente ficam em `envs/<env>.tfvars` (versionado, sem segredos). Um `<env>.tfvars` local, fora do git, ainda é lido por cima.

O script cria o bucket de estado, sobe o básico, copia os pesos dos modelos para um bucket na região da GPU (job `multua-<env>-prefetch`), faz o build das imagens no Cloud Build e aplica tudo. Pode rodar de novo a cada versão nova. No fim mostra o comando para compilar o app do Mac apontando para a nuvem (`--dart-define=API_URL=...`); compilado assim, o app usa o texto, a transcrição e a voz da GPU em vez dos modelos do Mac.

### Ligação de voz na GPU

| Etapa | Onde | Modelo |
|---|---|---|
| Transcrição | inferência (L4) | Whisper large-v3 turbo (faster-whisper, fp16) |
| Texto | vLLM (RTX PRO 6000) | Qwen4 35B-A3B FP8 |
| Voz clonada | inferência (L4) | Qwen3-TTS 1.7B Base com CUDA graphs (faster-qwen3-tts), em trechos de ~0,33 s |

Os pesos ficam no bucket `<projeto>-multua-<env>-models`, montado em `/models` nos dois serviços, e a imagem da inferência fica no registro da região da GPU: assim a partida a frio não baixa nada do Hugging Face. `live_tts_model` troca a voz para o 0.6B se a latência pedir.

## CI/CD (GitHub Actions)

- **Cada PR** (`.github/workflows/ci.yml`): só as partes que mudaram. API (clippy e testes), backoffice (lint e build), inferência (pytest), app (analyze, testes e build web; build de iOS e macOS num runner macOS, sem assinatura), infra (`terraform fmt` e `validate`).
- **Cada push na main** (`.github/workflows/deploy.yml`): roda o mesmo CI e, se passar, `deploy/cloud.sh` no ambiente dev. Um deploy por vez; se um deploy do Mac estiver rodando, o do GitHub espera a trava do estado.
- **Sem chave JSON**: o job troca o token OIDC do GitHub por credenciais curtas da conta `multua-dev-deploy` (Workload Identity Federation, `github.tf`). A condição só aceita push ou disparo manual na `main` deste repositório (pelo ID numérico), então PRs e forks não recebem credencial. Nenhum segredo fica no GitHub: Neon, Resend e o resto vêm do Secret Manager.
- **Primeira vez**: o pool e a conta de deploy são criados pelo próprio `deploy/cloud.sh`, então basta rodá-lo uma vez do Mac depois de mesclar (com o login de quem administra o projeto e o faturamento). Depois disso a main sobe sozinha. Para desligar: `github_deploy = false` no `envs/<env>.tfvars`.
- O app do iPhone e do Mac continua sendo instalado à mão (conta Apple gratuita não permite distribuição automática).

## Passo a passo manual

```bash
cd infra
cp terraform.tfvars.example dev.tfvars      # ajuste project_id e admin_email

# Bucket para o estado (uma vez por projeto)
gcloud storage buckets create gs://<projeto>-tfstate --location=southamerica-east1

# Chave da Neon (console.neon.tech, Settings > API keys). Plano gratuito serve para começar.
export NEON_API_KEY=...

terraform init -backend-config="bucket=<projeto>-tfstate" -backend-config="prefix=multua/dev"
terraform apply -var-file=dev.tfvars        # sobe tudo com uma imagem de exemplo

# Chave da Anthropic
echo -n "$ANTHROPIC_API_KEY" | gcloud secrets versions add multua-dev-anthropic-api-key --data-file=-

# Build das imagens com a URL da API que o apply mostrou
cd ..
gcloud builds submit --config cloudbuild.yaml \
  --substitutions=_REGION=southamerica-east1,_API_URL=$(terraform -chdir=infra output -raw api_url),_TAG=$(git rev-parse --short HEAD)

# Aponte as imagens no dev.tfvars (api_image, backoffice_image, webapp_image) e aplique de novo
terraform -chdir=infra apply -var-file=dev.tfvars

# Senha do admin inicial
gcloud secrets versions access latest --secret=multua-dev-admin-password
```

Precisa do Terraform 1.11 ou mais novo: a URL do banco vai para o Secret Manager como valor somente escrita, sem passar pelo estado.

## Orçamento e bloqueio

`budget_alert` (padrão 100) manda email aos administradores do faturamento a 50%, 90% e 100%. Em `budget_block` (padrão 120) a função `multua-<env>-budget-guard` põe todos os serviços do Cloud Run em escala manual com 0 instâncias: nada mais sobe nem cobra, e os dados ficam. Para liberar, rode `deploy/cloud.sh` (ou `terraform apply`) de novo. O Google atualiza o gasto algumas vezes por dia, então o bloqueio vem com algum atraso. `budget_currency` tem de ser a moeda da conta de faturamento.

## Banco

`database = "neon"` (padrão) cria um projeto na Neon em São Paulo (`aws-sa-east-1`, perto do Cloud Run em `southamerica-east1`), com o banco `multua` e o usuário `multua_api`, e grava a URL direta com TLS no segredo `multua-<env>-database-url`. A API usa a conexão direta, não o pooler, porque as migrações do SQLx usam advisory lock. O pool da API fecha conexões ociosas depois de 60 s para não segurar o banco ligado.

`database = "cloudsql"` volta ao Cloud SQL (`db_tier`, `db_high_availability`), ligado 24 h.

Para migrar dados de um para o outro: `pg_dump --no-owner --no-acl` do antigo e `psql` no novo, com a API parada (`api_max_instances = 0` por um momento) para não perder escrita.

## Ambientes

Um estado por ambiente (prefixo diferente no bucket) e um `.tfvars` por ambiente. Em `prod` com uso contínuo, considere `api_min_instances = 1` e, se quiser o banco no Google, `database = "cloudsql"` com `db_high_availability = true`; a proteção contra exclusão do Cloud SQL e da API liga sozinha.

## Modelos open source com GPU

Por padrão nada com GPU é criado. Para subir o vLLM (Qwen4 35B-A3B) e o serviço de inferência:

```hcl
enable_gpu      = true
gpu_region      = "us-central1"   # southamerica-east1 não tem GPU no Cloud Run
inference_image = "southamerica-east1-docker.pkg.dev/<projeto>/multua/inference:<tag>"
```

Os dois serviços escalam a zero; o primeiro pedido depois de ocioso espera o modelo carregar (a API acorda os dois no login para esconder isso, veja acima). A cota padrão de GPU por região é pequena (3 L4); peça aumento antes de produção.

## Conectores

Depois do `apply`, cadastre as URLs de `terraform output oauth_redirect_uris` e `webhook_urls` nos apps de Slack, Google, Microsoft e Meta, preencha os `*_client_id` nas variáveis e troque os segredos:

```bash
echo -n "<valor>" | gcloud secrets versions add multua-<env>-slack-client-secret --data-file=-
```

A chave do cofre de tokens (`token-encryption-key`) é gerada pelo Terraform. Não troque depois de ter canais conectados: os tokens salvos deixam de abrir.
