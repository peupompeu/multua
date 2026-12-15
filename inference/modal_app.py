"""Serviço de inferência no Modal (inference_provider = "modal", ver infra/inference.tf).

O mesmo contêiner do Cloud Run (inference/Dockerfile) e a mesma API HTTP (multua_inference.app),
com duas diferenças que cortam custo e espera:

- Snapshot da GPU: na primeira subida depois de um deploy, o Modal carrega a voz clonada
  (Qwen3-TTS com CUDA graphs), o Whisper e o Kokoro e guarda a memória da CPU e da GPU. As
  partidas seguintes restauram esse retrato em segundos, em vez de ~2 min carregando.
- Desliga rápido: sem pedidos por MODAL_SCALEDOWN segundos, a GPU desliga e para de cobrar.

Os pesos ficam dentro da imagem (baixados no build), não num volume: o snapshot aponta para
eles e a imagem não muda entre restaurações.

Deploy (o deploy/cloud.sh faz isto sozinho, com o token do Secret Manager):
    MULTUA_ENV=dev modal deploy inference/modal_app.py

Variáveis lidas no deploy:
    MULTUA_ENV        ambiente (dev, prod); nome do app e do segredo do Modal
    MODAL_GPU         GPU (padrão L4)
    MODAL_SCALEDOWN   segundos parada até desligar (padrão 60)
    MODAL_SNAPSHOT    1 (padrão) usa snapshot da GPU; 0 carrega do zero a cada partida
    LIVE_TTS_MODEL    voz clonada (padrão Qwen/Qwen3-TTS-12Hz-1.7B-Base)

O segredo multua-<env>-inference no Modal guarda INFERENCE_TOKEN, o mesmo do Secret Manager.
"""

from __future__ import annotations

import os
from pathlib import Path

import modal

ENV = os.environ.get("MULTUA_ENV", "dev")
GPU = os.environ.get("MODAL_GPU", "L4")
SCALEDOWN = max(2, int(os.environ.get("MODAL_SCALEDOWN", "60")))
SNAPSHOT = os.environ.get("MODAL_SNAPSHOT", "1") != "0"
TTS_REPO = os.environ.get("LIVE_TTS_MODEL", "Qwen/Qwen3-TTS-12Hz-1.7B-Base")
WHISPER_REPO = "mobiuslabsgmbh/faster-whisper-large-v3-turbo"
KOKORO_REPO = "hexgrad/Kokoro-82M"

WEIGHTS = "/weights"
HERE = Path(__file__).resolve().parent


def weights_dir(repo: str) -> str:
    return f"{WEIGHTS}/{repo.split('/')[-1]}"


def _download() -> None:
    from huggingface_hub import snapshot_download

    for repo in (TTS_REPO, WHISPER_REPO):
        snapshot_download(repo, local_dir=weights_dir(repo))
    # O Kokoro procura no cache do Hugging Face (HF_HOME=/models no Dockerfile).
    snapshot_download(KOKORO_REPO)


image = (
    modal.Image.from_dockerfile(str(HERE / "Dockerfile"), context_dir=str(HERE))
    .run_function(_download)
    .env(
        {
            "MULTUA_BACKEND": "models",
            "LIVE_TTS_ENGINE": "cuda",
            "LIVE_TTS_MODEL": weights_dir(TTS_REPO),
            "LIVE_TTS_CHUNK": "4",
            "WHISPER_MODEL": weights_dir(WHISPER_REPO),
            "KOKORO_DEVICE": "cuda",
            # Os modelos carregam no snapshot (load abaixo), não no startup do FastAPI.
            "WARM_MODELS": "none",
            "HF_HUB_OFFLINE": "1",
            # torch.compile dentro do snapshot falha com várias threads de compilação.
            "TORCHINDUCTOR_COMPILE_THREADS": "1",
        }
    )
)

app = modal.App(f"multua-{ENV}-inference", image=image)

snapshot_opts: dict = {}
if SNAPSHOT:
    snapshot_opts = {"enable_memory_snapshot": True, "experimental_options": {"enable_gpu_snapshot": True}}


@app.cls(
    gpu=GPU,
    cpu=4,
    memory=16384,
    timeout=900,
    scaledown_window=SCALEDOWN,
    min_containers=0,
    max_containers=1,
    secrets=[modal.Secret.from_name(f"multua-{ENV}-inference")],
    **snapshot_opts,
)
@modal.concurrent(max_inputs=2)
class Inference:
    @modal.enter(snap=True)
    def load(self) -> None:
        # Com snapshot, isto roda uma vez por deploy e a memória (CPU e GPU) fica guardada.
        # Sem snapshot, roda a cada partida.
        from multua_inference import app as srv

        steps = {
            "speak": lambda: srv.backend.speak("Oi.", "pf_dora", 1.0),
            "transcribe": srv.backend._load_whisper,
            "live": srv.live.load,
        }
        for name, step in steps.items():
            srv.WARM[name] = "carregando"
            try:
                step()
                srv.WARM[name] = "pronto"
            except Exception as e:  # noqa: BLE001 - o uso tenta carregar de novo
                srv.WARM[name] = f"falhou: {e}"[:200]
        srv.WARM["voice"] = srv.WARM["live"]  # o Estúdio usa o mesmo motor da ligação
        self.srv = srv

    @modal.enter(snap=False)
    def after_restore(self) -> None:
        # O token vem do segredo a cada partida: trocar o token não exige snapshot novo.
        token = os.environ.get("INFERENCE_TOKEN", "")
        if not token:
            # Sem token a API de inferência aceitaria qualquer um: melhor não subir.
            raise RuntimeError(f"falta INFERENCE_TOKEN no segredo multua-{ENV}-inference do Modal")
        self.srv.TOKEN = token

    @modal.asgi_app(label=f"multua-{ENV}-inference")
    def web(self):
        return self.srv.app
