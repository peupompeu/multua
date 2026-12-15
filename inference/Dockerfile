# Serviço de inferência com GPU (Cloud Run L4). Os pesos ficam num bucket do GCS montado
# em /models (veja infra/models.tf); sem o bucket, são baixados do Hugging Face na subida.
FROM nvidia/cuda:12.8.1-cudnn-runtime-ubuntu24.04

ENV DEBIAN_FRONTEND=noninteractive PIP_NO_CACHE_DIR=1 PYTHONUNBUFFERED=1 \
    HF_HOME=/models PORT=8080 MULTUA_BACKEND=models
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3 python3-venv python3-pip python3-dev build-essential cmake ffmpeg git libsndfile1 sox espeak-ng \
    && rm -rf /var/lib/apt/lists/*
RUN python3 -m venv /venv
ENV PATH=/venv/bin:$PATH

WORKDIR /srv
# Dependências antes do código: mudar o Python não reinstala o torch (vários GB).
COPY pyproject.toml ./
RUN mkdir -p multua_inference/handwriting && touch multua_inference/__init__.py multua_inference/handwriting/__init__.py
# WITH_MODELS=0 gera uma imagem leve só com o backend stub (desenvolvimento).
ARG WITH_MODELS=1
RUN if [ "$WITH_MODELS" = "1" ]; then \
      pip install torch torchaudio --index-url https://download.pytorch.org/whl/cu128 && pip install '.[gpu]' ; \
    else pip install . ; fi
COPY multua_inference ./multua_inference
RUN pip install --no-deps --force-reinstall .

# MuseTalk (MIT) para vídeo com sincronia labial. Opcional porque as dependências
# (mmcv, mmpose) são pesadas: sem ele, o vídeo sai com a foto parada e a voz clonada.
ARG INSTALL_MUSETALK=0
RUN if [ "$INSTALL_MUSETALK" = "1" ]; then \
      git clone --depth 1 https://github.com/TMElyralab/MuseTalk /opt/musetalk \
      && pip install -r /opt/musetalk/requirements.txt \
      && cd /opt/musetalk && sh ./download_weights.sh ; \
    fi
ENV MUSETALK_DIR=/opt/musetalk

EXPOSE 8080
CMD ["sh", "-c", "uvicorn multua_inference.app:app --host 0.0.0.0 --port ${PORT}"]
