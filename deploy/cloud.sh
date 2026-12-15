#!/usr/bin/env bash
# Sobe o Multua inteiro no Google Cloud, com a ligação de voz servida pela GPU.
#
# Pré-requisitos (uma vez, no seu computador):
#   brew install --cask google-cloud-sdk && brew install terraform
#   gcloud auth login && gcloud auth application-default login
#
# A chave da Neon (console.neon.tech > Settings > API keys) fica no Secret Manager:
#   pbpaste | tr -d '\n' | gcloud secrets versions add multua-<env>-neon-api-key --data-file=-
# Se NEON_API_KEY estiver no ambiente e o segredo ainda não existir, o script o cria com ela.
#   EMAIL_FROM (opcional) troca o remetente; padrão "Multua <conta@mail.multua.com>"
#
# Segredos ficam no Secret Manager. A chave do Resend (recuperação de senha) vai direto para lá:
#   pbpaste | tr -d '\n' | gcloud secrets versions add multua-<env>-resend-api-key --data-file=-
#
# Uso:
#   deploy/cloud.sh                    # projeto "multua", ambiente "dev"
#   PROJECT=meu-projeto ENVIRONMENT=prod deploy/cloud.sh
#
# O GitHub Actions roda este mesmo script a cada push na main (.github/workflows/deploy.yml),
# autenticado pela conta multua-<env>-deploy via Workload Identity Federation (infra/github.tf).
#
# Etapas (pode rodar de novo a qualquer momento; o que já existe fica como está):
#   1. bucket de estado do Terraform e o básico (registros, bucket de modelos, job de download)
#   2. download dos pesos dos modelos para o bucket (em paralelo com o build)
#   3. build das imagens no Cloud Build
#   4. apply completo: banco Neon, API, backoffice, webapp e os serviços com GPU
#
# Fornecedor da inferência (voz e transcrição): inference_provider em infra/envs/<env>.tfvars
# (cloudrun, modal ou url; veja infra/inference.tf). INFERENCE_PROVIDER no ambiente vence.
# Com modal, o token do Modal (modal.com > Settings > API tokens) fica no Secret Manager:
#   printf '%s' ak-... | gcloud secrets versions add multua-<env>-modal-token-id --data-file=-
#   printf '%s' as-... | gcloud secrets versions add multua-<env>-modal-token-secret --data-file=-
set -euo pipefail

PROJECT="${PROJECT:-multua}"
ENVIRONMENT="${ENVIRONMENT:-dev}"
REGION="${REGION:-southamerica-east1}"
GPU_REGION="${GPU_REGION:-us-central1}"
ENABLE_GPU="${ENABLE_GPU:-true}"
TAG="${TAG:-$(git rev-parse --short HEAD)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="multua-${ENVIRONMENT}"

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
die() { printf '\033[31merro:\033[0m %s\n' "$*" >&2; exit 1; }

command -v gcloud >/dev/null || die "instale o gcloud: brew install --cask google-cloud-sdk"
command -v terraform >/dev/null || die "instale o terraform: brew install terraform"
ACCOUNT="$(gcloud config get-value account 2>/dev/null)"
[ -n "$ACCOUNT" ] || die "entre no Google: gcloud auth login && gcloud auth application-default login"
gcloud auth application-default print-access-token >/dev/null 2>&1 \
  || die "falta o login de aplicação: gcloud auth application-default login"

gcloud config set project "$PROJECT" >/dev/null

# No GitHub Actions a conta é a de serviço do deploy: o admin continua o que já está na API.
if [ -z "${ADMIN_EMAIL:-}" ] && [[ "$ACCOUNT" == *.gserviceaccount.com ]]; then
  ADMIN_EMAIL="$(gcloud run services describe "${NAME}-api" --region "$REGION" \
    --format=json 2>/dev/null | python3 -c 'import json,sys
for e in json.load(sys.stdin)["spec"]["template"]["spec"]["containers"][0].get("env", []):
    if e.get("name") == "ADMIN_EMAIL": print(e.get("value", ""))' || true)"
  [ -n "$ADMIN_EMAIL" ] || die "defina ADMIN_EMAIL (a API ainda não existe para ler o atual)"
fi
ADMIN_EMAIL="${ADMIN_EMAIL:-$ACCOUNT}"

# Chave da Neon: do Secret Manager. Vinda do ambiente, vai para lá na primeira vez.
NEON_SECRET="${NAME}-neon-api-key"
neon_from_secret() {
  gcloud secrets versions access latest --secret="$NEON_SECRET" 2>/dev/null || true
}
if [ -n "${NEON_API_KEY:-}" ]; then
  if ! gcloud secrets describe "$NEON_SECRET" >/dev/null 2>&1; then
    gcloud services enable secretmanager.googleapis.com
    gcloud secrets create "$NEON_SECRET" --replication-policy=automatic --labels=app=multua,env="$ENVIRONMENT" >/dev/null
  fi
  if [ -z "$(neon_from_secret)" ]; then
    printf '%s' "$NEON_API_KEY" | gcloud secrets versions add "$NEON_SECRET" --data-file=- >/dev/null
    echo "chave da Neon gravada em $NEON_SECRET; pode tirar NEON_API_KEY do ambiente"
  fi
else
  NEON_API_KEY="$(neon_from_secret)"
  [ -n "$NEON_API_KEY" ] || die "grave a chave da Neon: pbpaste | tr -d '\\n' | gcloud secrets versions add $NEON_SECRET --data-file=- (crie antes com: gcloud secrets create $NEON_SECRET)"
fi
export NEON_API_KEY
NUMBER="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
# A URL do Cloud Run é determinística: dá para buildar o front antes de a API existir.
API_URL="https://${NAME}-api-${NUMBER}.${REGION}.run.app"

say "Projeto $PROJECT ($NUMBER), ambiente $ENVIRONMENT, admin $ADMIN_EMAIL"

STATE_BUCKET="${PROJECT}-tfstate"
if ! gcloud storage buckets describe "gs://$STATE_BUCKET" >/dev/null 2>&1; then
  say "Criando o bucket de estado gs://$STATE_BUCKET"
  gcloud services enable storage.googleapis.com cloudresourcemanager.googleapis.com serviceusage.googleapis.com
  gcloud storage buckets create "gs://$STATE_BUCKET" --location="$REGION" --uniform-bucket-level-access
  gcloud storage buckets update "gs://$STATE_BUCKET" --versioning
fi

cd "$ROOT/infra"
# Um deploy do Mac e um do GitHub ao mesmo tempo: o segundo espera a trava do estado.
export TF_CLI_ARGS_apply="-lock-timeout=30m" TF_CLI_ARGS_import="-lock-timeout=30m"
terraform init -input=false -reconfigure \
  -backend-config="bucket=$STATE_BUCKET" -backend-config="prefix=multua/$ENVIRONMENT" >/dev/null

TFVARS=(
  -var "project_id=$PROJECT"
  -var "environment=$ENVIRONMENT"
  -var "region=$REGION"
  -var "gpu_region=$GPU_REGION"
  -var "admin_email=$ADMIN_EMAIL"
)
[ -n "${EMAIL_FROM:-}" ] && TFVARS+=(-var "email_from=$EMAIL_FROM")
# Variáveis do ambiente versionadas (envs/<env>.tfvars) e, por cima, um arquivo local opcional
# fora do git (<env>.tfvars) para testes no Mac.
[ -f "envs/$ENVIRONMENT.tfvars" ] && TFVARS+=(-var-file "envs/$ENVIRONMENT.tfvars")
[ -f "$ENVIRONMENT.tfvars" ] && TFVARS+=(-var-file "$ENVIRONMENT.tfvars")

# Lê uma variável simples dos .tfvars (o arquivo local vence o versionado).
tfvar() {
  local v="" f
  for f in "envs/$ENVIRONMENT.tfvars" "$ENVIRONMENT.tfvars"; do
    [ -f "$f" ] || continue
    local line
    line="$(grep -E "^[[:space:]]*$1[[:space:]]*=" "$f" | tail -1 || true)"
    [ -n "$line" ] && v="$(printf '%s' "${line#*=}" | sed -E 's/#.*//; s/^[[:space:]]*"?//; s/"?[[:space:]]*$//')"
  done
  printf '%s' "${v:-$2}"
}
INFERENCE_PROVIDER="${INFERENCE_PROVIDER:-$(tfvar inference_provider cloudrun)}"
TFVARS+=(-var "inference_provider=$INFERENCE_PROVIDER")
echo "inferência: $INFERENCE_PROVIDER"
MODAL_GPU="$(tfvar modal_gpu L4)"
MODAL_SCALEDOWN="$(tfvar modal_scaledown_seconds 60)"
INFERENCE_ON_CLOUDRUN=false
[ "$INFERENCE_PROVIDER" = cloudrun ] && [ "$ENABLE_GPU" = true ] && INFERENCE_ON_CLOUDRUN=true

# Segredo do Resend criado à mão antes do Terraform: traz para o estado em vez de recriar.
if gcloud secrets describe "${NAME}-resend-api-key" >/dev/null 2>&1 \
  && ! terraform state show google_secret_manager_secret.resend_api_key >/dev/null 2>&1; then
  terraform import -input=false "${TFVARS[@]}" google_secret_manager_secret.resend_api_key "projects/$PROJECT/secrets/${NAME}-resend-api-key" >/dev/null
  echo "segredo ${NAME}-resend-api-key importado"
fi
if gcloud secrets describe "$NEON_SECRET" >/dev/null 2>&1 \
  && ! terraform state show google_secret_manager_secret.neon_api_key >/dev/null 2>&1; then
  terraform import -input=false "${TFVARS[@]}" google_secret_manager_secret.neon_api_key "projects/$PROJECT/secrets/$NEON_SECRET" >/dev/null
  echo "segredo $NEON_SECRET importado"
fi

# Segredos do Modal criados à mão: traz para o estado em vez de recriar.
if [ "$INFERENCE_PROVIDER" = "modal" ]; then
  for s in modal-token-id modal-token-secret; do
    if gcloud secrets describe "${NAME}-$s" >/dev/null 2>&1 \
      && ! terraform state show "google_secret_manager_secret.modal[\"$s\"]" >/dev/null 2>&1; then
      terraform import -input=false "${TFVARS[@]}" "google_secret_manager_secret.modal[\"$s\"]" "projects/$PROJECT/secrets/${NAME}-$s" >/dev/null
      echo "segredo ${NAME}-$s importado"
    fi
  done
fi

say "1/4 Básico: APIs do Google, registros de imagens, bucket de modelos, conta do build"
terraform apply -input=false -auto-approve "${TFVARS[@]}" \
  -target=google_project_service.services \
  -target=google_artifact_registry_repository.images \
  -target=google_artifact_registry_repository.gpu_images \
  -target=google_cloud_run_v2_job.prefetch \
  -target=google_project_iam_member.build \
  -target=google_secret_manager_secret.resend_api_key \
  -target=google_secret_manager_secret.neon_api_key \
  -target=google_secret_manager_secret.modal

# O Cloud Run só sobe se o segredo tiver uma versão. Enquanto a chave real do Resend não for
# gravada, fica um valor provisório (a API liga o envio só com uma chave "re_...").
RESEND_SECRET="${NAME}-resend-api-key"
if [ -z "$(gcloud secrets versions list "$RESEND_SECRET" --filter=state:ENABLED --limit=1 --format='value(name)')" ]; then
  printf 'nao-configurado' | gcloud secrets versions add "$RESEND_SECRET" --data-file=- >/dev/null
  echo "aviso: $RESEND_SECRET sem chave real; recuperação de senha desligada até gravar a chave"
fi

PREFETCH_EXEC=""
if [ "$INFERENCE_ON_CLOUDRUN" = "true" ]; then
  say "2/4 Baixando os pesos dos modelos para o bucket (em segundo plano, ~40 GB)"
  PREFETCH_EXEC="$(gcloud run jobs execute "${NAME}-prefetch" --region "$GPU_REGION" --async \
    --format='value(metadata.name)')"
  echo "execução: $PREFETCH_EXEC"
fi

# A tag de cada imagem é o hash do que entra nela: a que já está no registro não é
# reconstruída (a da GPU leva 20 a 30 min). Pasta com mudança não commitada ganha tag nova.
tag_for() {
  local tag
  tag="$({ for p in "$@"; do git -C "$ROOT" rev-parse "HEAD:$p"; done; echo "$API_URL"; } | shasum | cut -c1-12)"
  [ -z "$(git -C "$ROOT" status --porcelain -- "$@")" ] || tag="$tag-$(date +%s)"
  echo "$tag"
}
API_TAG="$(tag_for api)"
BACKOFFICE_TAG="$(tag_for backoffice deploy/nginx-spa.conf)"
WEBAPP_TAG="$(tag_for app deploy/nginx-spa.conf)"
INFERENCE_TAG="$(tag_for inference)"

say "3/4 Build das imagens que mudaram (api $API_TAG, inferência $INFERENCE_TAG)"
cd "$ROOT"
# Na primeira vez a conta do build acabou de ser criada e o IAM leva alguns minutos para
# propagar (o Cloud Build responde 403 PERMISSION_DENIED): tenta de novo antes de desistir.
BUILD_LOG="$(mktemp)"
for attempt in 1 2 3 4 5; do
  if gcloud builds submit --config cloudbuild.yaml \
    --region "$REGION" \
    --service-account "projects/$PROJECT/serviceAccounts/${NAME}-build@${PROJECT}.iam.gserviceaccount.com" \
    --substitutions "_REGION=$REGION,_GPU_REGION=$GPU_REGION,_API_URL=$API_URL,_API_TAG=$API_TAG,_BACKOFFICE_TAG=$BACKOFFICE_TAG,_WEBAPP_TAG=$WEBAPP_TAG,_INFERENCE_TAG=$INFERENCE_TAG,_SKIP_INFERENCE=$([ "$INFERENCE_ON_CLOUDRUN" = true ] && echo 0 || echo 1)" 2>&1 | tee "$BUILD_LOG"; then
    break # com pipefail, o status é o do gcloud
  fi
  # Só repete a recusa na entrada; um build que rodou e falhou não adianta repetir.
  grep -q PERMISSION_DENIED "$BUILD_LOG" || die "o build falhou (veja acima)"
  [ "$attempt" = 5 ] && die "o Cloud Build recusou 5 vezes (PERMISSION_DENIED)"
  echo "build recusado; tentando de novo em 60 s ($attempt/5)"
  sleep 60
done

if [ -n "$PREFETCH_EXEC" ]; then
  say "Esperando o download dos modelos terminar"
  while :; do
    done_at="$(gcloud run jobs executions describe "$PREFETCH_EXEC" --region "$GPU_REGION" --format='value(status.completionTime)')"
    if [ -n "$done_at" ]; then
      ok="$(gcloud run jobs executions describe "$PREFETCH_EXEC" --region "$GPU_REGION" --format='value(status.succeededCount)')"
      [ "${ok:-0}" -ge 1 ] && { echo "modelos no bucket"; break; }
      die "o download falhou; veja: gcloud run jobs executions describe $PREFETCH_EXEC --region $GPU_REGION"
    fi
    sleep 30
  done
fi

if [ "$INFERENCE_PROVIDER" = "modal" ]; then
  say "Inferência no Modal"
  secret_value() { gcloud secrets versions access latest --secret="$1" 2>/dev/null || true; }
  MODAL_TOKEN_ID="$(secret_value "${NAME}-modal-token-id")"
  MODAL_TOKEN_SECRET="$(secret_value "${NAME}-modal-token-secret")"
  [ -n "$MODAL_TOKEN_ID" ] && [ -n "$MODAL_TOKEN_SECRET" ] \
    || die "grave o token do Modal: printf '%s' ak-... | gcloud secrets versions add ${NAME}-modal-token-id --data-file=- (e o as-... em ${NAME}-modal-token-secret)"
  export MODAL_TOKEN_ID MODAL_TOKEN_SECRET
  # A senha que a API manda para a inferência: a mesma do Secret Manager, copiada para o Modal.
  # Na primeira vez ela ainda não existe (o Terraform cria no passo 4): cria antes.
  if [ -z "$(secret_value "${NAME}-inference-token")" ]; then
    (cd "$ROOT/infra" && terraform apply -input=false -auto-approve "${TFVARS[@]}" \
      -target='google_secret_manager_secret_version.generated["inference-token"]' >/dev/null)
  fi
  INFERENCE_TOKEN="$(secret_value "${NAME}-inference-token")"
  [ -n "$INFERENCE_TOKEN" ] || die "não consegui ler ${NAME}-inference-token"

  MODAL_VENV="${MODAL_VENV:-$HOME/.cache/multua-modal-venv}"
  # python-dotenv: o `modal secret create --from-dotenv` abaixo precisa dele.
  if [ ! -x "$MODAL_VENV/bin/modal" ] || ! "$MODAL_VENV/bin/python" -c 'import dotenv' 2>/dev/null; then
    python3 -m venv "$MODAL_VENV"
    "$MODAL_VENV/bin/pip" install -q 'modal>=1.0,<2' python-dotenv
  fi
  MODAL="$MODAL_VENV/bin/modal"
  # Arquivo temporário só legível por você, para o token não aparecer na lista de processos.
  # JSON e não .env: o --from-dotenv do Modal pede o python-dotenv, que o CLI não instala.
  TOKEN_JSON="$(umask 077 && mktemp)"
  INFERENCE_TOKEN="$INFERENCE_TOKEN" python3 -c 'import json, os; print(json.dumps({"INFERENCE_TOKEN": os.environ["INFERENCE_TOKEN"]}))' >"$TOKEN_JSON"
  "$MODAL" secret create "multua-${ENVIRONMENT}-inference" --force --from-json "$TOKEN_JSON" >/dev/null \
    || { rm -f "$TOKEN_JSON"; die "não consegui gravar o segredo multua-${ENVIRONMENT}-inference no Modal"; }
  rm -f "$TOKEN_JSON"
  DEPLOY_LOG="$(mktemp)"
  (cd "$ROOT" && MULTUA_ENV="$ENVIRONMENT" \
    MODAL_GPU="$MODAL_GPU" \
    MODAL_SCALEDOWN="$MODAL_SCALEDOWN" \
    "$MODAL" deploy inference/modal_app.py 2>&1 | tee "$DEPLOY_LOG") || die "o modal deploy falhou (veja acima)"
  MODAL_URL="$(grep -oE 'https://[A-Za-z0-9.-]+\.modal\.run' "$DEPLOY_LOG" | tail -1)"
  [ -n "$MODAL_URL" ] || die "não achei a URL do Modal na saída do deploy"
  echo "inferência em $MODAL_URL"
  TFVARS+=(-var "inference_url=$MODAL_URL")
fi

say "4/4 Subindo tudo"
REG="${REGION}-docker.pkg.dev/${PROJECT}/multua"
cd "$ROOT/infra"
terraform apply -input=false -auto-approve "${TFVARS[@]}" \
  -var "enable_gpu=$ENABLE_GPU" \
  -var "api_image=$REG/api:$API_TAG" \
  -var "backoffice_image=$REG/backoffice:$BACKOFFICE_TAG" \
  -var "webapp_image=$REG/webapp:$WEBAPP_TAG" \
  -var "inference_image=${GPU_REGION}-docker.pkg.dev/${PROJECT}/multua/inference:$INFERENCE_TAG"

say "Pronto"
terraform output

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Deploy $ENVIRONMENT ($TAG)"
    echo
    echo "| Serviço | URL |"
    echo "|---|---|"
    for out in api_url backoffice_url webapp_url; do
      url="$(terraform output -raw "$out" 2>/dev/null || true)"
      [ -n "$url" ] && echo "| ${out%_url} | $url |"
    done
  } >>"$GITHUB_STEP_SUMMARY"
fi
cat <<EOF

API:         $API_URL
Senha admin: gcloud secrets versions access latest --secret=${NAME}-admin-password

App do Mac com a escolha "Neste Mac / Na nuvem" (Ajustes e tela de login):
  cd app && flutter build macos --release --dart-define=CLOUD_API_URL=$API_URL
App do iPhone (sempre na nuvem):
  cd app && flutter build ios --release --dart-define=CLOUD_API_URL=$API_URL
EOF
