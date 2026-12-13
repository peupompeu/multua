# Infra (Terraform, GCP)

Cria, por ambiente: Artifact Registry, Cloud SQL Postgres 16, segredos no Secret Manager, contas de serviço e três serviços Cloud Run (`api`, `backoffice`, `webapp`).

## Primeiro deploy

```bash
cd infra
cp terraform.tfvars.example dev.tfvars      # ajuste project_id e admin_email

# Bucket para o estado (uma vez por projeto)
gcloud storage buckets create gs://<projeto>-tfstate --location=southamerica-east1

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

## Ambientes

Um estado por ambiente (prefixo diferente no bucket) e um `.tfvars` por ambiente. Em `prod`, ligue `db_high_availability = true` e `api_min_instances = 1`; a proteção contra exclusão do banco e da API liga sozinha.

## Modelos open source com GPU

Por padrão nada com GPU é criado. Para subir o vLLM (Qwen4 35B-A3B) e o serviço de inferência:

```hcl
enable_gpu      = true
gpu_region      = "us-central1"   # southamerica-east1 não tem GPU no Cloud Run
inference_image = "southamerica-east1-docker.pkg.dev/<projeto>/multua/inference:<tag>"
```

Os dois serviços escalam a zero; o primeiro pedido depois de ocioso espera o modelo carregar. A cota padrão de GPU por região é pequena (3 L4); peça aumento antes de produção.

## Conectores

Depois do `apply`, cadastre as URLs de `terraform output oauth_redirect_uris` e `webhook_urls` nos apps de Slack, Google, Microsoft e Meta, preencha os `*_client_id` nas variáveis e troque os segredos:

```bash
echo -n "<valor>" | gcloud secrets versions add multua-<env>-slack-client-secret --data-file=-
```

A chave do cofre de tokens (`token-encryption-key`) é gerada pelo Terraform. Não troque depois de ter canais conectados: os tokens salvos deixam de abrir.
