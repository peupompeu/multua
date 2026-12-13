#!/usr/bin/env bash
# Sobe o Multua inteiro no Google Cloud, com a ligação de voz servida pela GPU.
#
# Pré-requisitos (uma vez, no seu computador):
#   brew install --cask google-cloud-sdk && brew install terraform
#   gcloud auth login && gcloud auth application-default login
#   export NEON_API_KEY=...            # console.neon.tech > Settings > API keys
#   EMAIL_FROM (opcional) troca o remetente; padrão "Multua <conta@mail.multua.com>"
#
# Segredos ficam no Secret Manager. A chave do Resend (recuperação de senha) vai direto para lá:
#   pbpaste | tr -d '\n' | gcloud secrets versions add multua-<env>-resend-api-key --data-file=-
#
# Uso:
#   deploy/cloud.sh                    # projeto "multua", ambiente "dev"
#   PROJECT=meu-projeto ENVIRONMENT=prod deploy/cloud.sh
#
# Etapas (pode rodar de novo a qualquer momento; o que já existe fica como está):
#   1. bucket de estado do Terraform e o básico (registros, bucket de modelos, job de download)
#   2. download dos pesos dos modelos para o bucket (em paralelo com o build)
#   3. build das imagens no Cloud Build
#   4. apply completo: banco Neon, API, backoffice, webapp e os serviços com GPU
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
[ -n "${NEON_API_KEY:-}" ] || die "defina NEON_API_KEY (console.neon.tech > Settings > API keys)"
ACCOUNT="$(gcloud config get-value account 2>/dev/null)"
[ -n "$ACCOUNT" ] || die "entre no Google: gcloud auth login && gcloud auth application-default login"
gcloud auth application-default print-access-token >/dev/null 2>&1 \
  || die "falta o login de aplicação: gcloud auth application-default login"
ADMIN_EMAIL="${ADMIN_EMAIL:-$ACCOUNT}"

gcloud config set project "$PROJECT" >/dev/null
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
# Variáveis extras do ambiente (ex.: neon_org_id, llm_gpu) num arquivo opcional.
[ -f "$ENVIRONMENT.tfvars" ] && TFVARS+=(-var-file "$ENVIRONMENT.tfvars")

# Segredo do Resend criado à mão antes do Terraform: traz para o estado em vez de recriar.
if gcloud secrets describe "${NAME}-resend-api-key" >/dev/null 2>&1 \
  && ! terraform state show google_secret_manager_secret.resend_api_key >/dev/null 2>&1; then
  terraform import -input=false "${TFVARS[@]}" google_secret_manager_secret.resend_api_key "projects/$PROJECT/secrets/${NAME}-resend-api-key" >/dev/null
  echo "segredo ${NAME}-resend-api-key importado"
fi

say "1/4 Básico: APIs do Google, registros de imagens, bucket de modelos, conta do build"
terraform apply -input=false -auto-approve "${TFVARS[@]}" \
  -target=google_project_service.services \
  -target=google_artifact_registry_repository.images \
  -target=google_artifact_registry_repository.gpu_images \
  -target=google_cloud_run_v2_job.prefetch \
  -target=google_project_iam_member.build \
  -target=google_secret_manager_secret.resend_api_key

# O Cloud Run só sobe se o segredo tiver uma versão. Enquanto a chave real do Resend não for
# gravada, fica um valor provisório (a API liga o envio só com uma chave "re_...").
RESEND_SECRET="${NAME}-resend-api-key"
if [ -z "$(gcloud secrets versions list "$RESEND_SECRET" --filter=state:ENABLED --limit=1 --format='value(name)')" ]; then
  printf 'nao-configurado' | gcloud secrets versions add "$RESEND_SECRET" --data-file=- >/dev/null
  echo "aviso: $RESEND_SECRET sem chave real; recuperação de senha desligada até gravar a chave"
fi

PREFETCH_EXEC=""
if [ "$ENABLE_GPU" = "true" ]; then
  say "2/4 Baixando os pesos dos modelos para o bucket (em segundo plano, ~40 GB)"
  PREFETCH_EXEC="$(gcloud run jobs execute "${NAME}-prefetch" --region "$GPU_REGION" --async \
    --format='value(metadata.name)')"
  echo "execução: $PREFETCH_EXEC"
fi

say "3/4 Build das imagens (tag $TAG). A da GPU leva uns 20 a 30 min na primeira vez."
cd "$ROOT"
# Na primeira vez a conta do build acabou de ser criada e o IAM leva alguns minutos para
# propagar (o Cloud Build responde 403 PERMISSION_DENIED): tenta de novo antes de desistir.
BUILD_LOG="$(mktemp)"
for attempt in 1 2 3 4 5; do
  if gcloud builds submit --config cloudbuild.yaml \
    --region "$REGION" \
    --service-account "projects/$PROJECT/serviceAccounts/${NAME}-build@${PROJECT}.iam.gserviceaccount.com" \
    --substitutions "_REGION=$REGION,_GPU_REGION=$GPU_REGION,_API_URL=$API_URL,_TAG=$TAG" 2>&1 | tee "$BUILD_LOG"; then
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

say "4/4 Subindo tudo"
REG="${REGION}-docker.pkg.dev/${PROJECT}/multua"
cd "$ROOT/infra"
terraform apply -input=false -auto-approve "${TFVARS[@]}" \
  -var "enable_gpu=$ENABLE_GPU" \
  -var "api_image=$REG/api:$TAG" \
  -var "backoffice_image=$REG/backoffice:$TAG" \
  -var "webapp_image=$REG/webapp:$TAG" \
  -var "inference_image=${GPU_REGION}-docker.pkg.dev/${PROJECT}/multua/inference:$TAG"

say "Pronto"
terraform output
cat <<EOF

API:         $API_URL
Senha admin: gcloud secrets versions access latest --secret=${NAME}-admin-password

App do Mac com a escolha "Neste Mac / Na nuvem" (Ajustes e tela de login):
  cd app && flutter build macos --release --dart-define=CLOUD_API_URL=$API_URL
App do iPhone (sempre na nuvem):
  cd app && flutter build ios --release --dart-define=CLOUD_API_URL=$API_URL
EOF
