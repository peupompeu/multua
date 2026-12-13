"""Bloqueio por orçamento: desliga os serviços do Multua quando o gasto do mês passa do limite.

O orçamento do faturamento publica o gasto num tópico do Pub/Sub (algumas vezes por dia).
Quando o custo do mês chega a BLOCK_AT (em moeda do faturamento), cada serviço do Cloud Run
da lista SERVICES vai para escala manual com 0 instâncias: nada mais sobe, nada mais cobra.
Os dados (banco, modelos, imagens) ficam intactos.

Para liberar: rode o deploy de novo (deploy/cloud.sh) ou, serviço a serviço,
  gcloud run services update <serviço> --region <região> --scaling=auto
"""

import base64
import json
import os

import functions_framework
import google.auth
import google.auth.transport.requests
import requests

RUN_API = "https://run.googleapis.com/v2"


def _session() -> requests.Session:
    creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
    creds.refresh(google.auth.transport.requests.Request())
    s = requests.Session()
    s.headers["Authorization"] = f"Bearer {creds.token}"
    return s


def _stop(s: requests.Session, service: str) -> str:
    # service = projects/<p>/locations/<r>/services/<nome>
    r = s.patch(
        f"{RUN_API}/{service}",
        params={"updateMask": "scaling"},
        json={"scaling": {"scalingMode": "MANUAL", "manualInstanceCount": 0}},
        timeout=60,
    )
    if r.status_code == 404:
        return "não existe"
    r.raise_for_status()
    return "parado"


@functions_framework.cloud_event
def guard(event) -> None:
    data = json.loads(base64.b64decode(event.data["message"]["data"]))
    cost = float(data.get("costAmount", 0))
    block_at = float(os.environ["BLOCK_AT"])
    currency = data.get("currencyCode", "")
    print(f"gasto do mês: {cost:.2f} {currency} (bloqueio em {block_at:.2f})")
    if cost < block_at:
        return
    s = _session()
    for service in json.loads(os.environ["SERVICES"]):
        try:
            print(service, _stop(s, service))
        except Exception as e:  # noqa: BLE001 - tenta parar os outros mesmo assim
            print(service, "falhou:", e)
