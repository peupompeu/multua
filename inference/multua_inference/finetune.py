"""Treino fino da voz no próprio Mac (MLX), para comparar quatro jeitos de treinar.

A receita é a do script oficial do Qwen3-TTS (finetuning/sft_12hz.py), reescrita em
MLX para rodar no chip do Mac:

- cada trecho da pessoa vira os 16 códigos do tokenizador de fala (12,5 por segundo);
- o modelo aprende a prever esses códigos a partir do texto, com o timbre médio da
  pessoa (x-vector) no lugar do falante, como na ligação;
- perda do "talker" (1º código de cada quadro) + 0,3 x perda do preditor dos outros 15;
- no fim, o timbre fica gravado no modelo como um falante fixo ("eu", linha 3000 da
  tabela de códigos). A voz treinada não precisa mais de áudio de referência: o prefixo
  fica menor e a primeira sílaba sai mais cedo.

Variantes (VARIANTS): o 0.6B (o mesmo modelo da ligação ao vivo) e o 1.7B, cada um em
LoRA (só adaptadores pequenos, ~30 MB) ou completo (todos os pesos do modelo de fala,
menos a tabela de texto, que não muda). O resultado vai para
FINETUNE_DIR/<voz>/<variante>/ e a ligação carrega dali.

Uma diferença em relação ao script oficial: lá o preditor dos 15 códigos recebe o
estado do talker na posição do próprio quadro; na geração (mlx-audio e qwen-tts) ele
recebe o estado da posição anterior, a que previu o 1º código. Aqui o treino segue a
geração.

FINETUNE_DIR          onde ficam as vozes treinadas (padrão ~/Library/Application
                      Support/Multua/vozes no Mac, ~/.multua/vozes fora dele)
FINETUNE_BASE_0_6B    pesos bf16 do 0.6B (padrão mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16)
FINETUNE_BASE_1_7B    pesos bf16 do 1.7B (padrão mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16)
FINETUNE_BITS         bits do modelo salvo/carregado (padrão 6, como a voz ao vivo; 0 = bf16)
"""

from __future__ import annotations

import functools
import json
import math
import os
import random
import shutil
import sys
import threading
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Callable

import numpy as np

SPEAKER = "eu"
SPEAKER_ROW = 3000
SUB_TALKER_WEIGHT = 0.3


@dataclass(frozen=True)
class Variant:
    name: str
    size: str  # "0.6b" | "1.7b"
    lora: bool
    lr: float
    epochs: int
    rank: int = 16
    alpha: float = 32.0

    @property
    def base(self) -> str:
        env = "FINETUNE_BASE_0_6B" if self.size == "0.6b" else "FINETUNE_BASE_1_7B"
        default = (
            "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16"
            if self.size == "0.6b"
            else "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16"
        )
        return os.environ.get(env, default)


# Taxas e épocas para 10 a 30 min de fala. O completo usa a taxa baixa do script
# oficial (com pesos em float32, para o passo não sumir no arredondamento do bf16).
VARIANTS: dict[str, Variant] = {
    v.name: v
    for v in (
        Variant("0.6b-lora", "0.6b", True, lr=1e-4, epochs=6),
        Variant("0.6b-full", "0.6b", False, lr=1e-5, epochs=4),
        Variant("1.7b-lora", "1.7b", True, lr=1e-4, epochs=6),
        Variant("1.7b-full", "1.7b", False, lr=1e-5, epochs=4),
    )
}

MIN_SECONDS = 1.0
MAX_SECONDS = 20.0
MIN_TOTAL_MINUTES = 5.0


def root_dir() -> Path:
    env = os.environ.get("FINETUNE_DIR")
    if env:
        return Path(env).expanduser()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Multua" / "vozes"
    return Path.home() / ".multua" / "vozes"


def voice_dir(voice: str, variant: str) -> Path:
    safe = "".join(ch for ch in voice if ch.isalnum() or ch in "-_")[:64] or "voz"
    return root_dir() / safe / variant


def bits() -> int:
    return int(os.environ.get("FINETUNE_BITS", "6"))


@dataclass
class Clip:
    samples: np.ndarray  # 24 kHz mono float32
    text: str


# Dados ------------------------------------------------------------------------


def usable(clips: list[Clip]) -> list[Clip]:
    """Trechos de 1 a 20 s com transcrição. Mais longos que isso só pesam na memória."""
    out = []
    for c in clips:
        secs = len(c.samples) / 24000
        if c.text.strip() and MIN_SECONDS <= secs <= MAX_SECONDS:
            out.append(c)
    return out


def total_minutes(clips: list[Clip]) -> float:
    return sum(len(c.samples) for c in clips) / 24000 / 60


def mean_speaker(model, clips: list[Clip], limit: int = 24):
    """Timbre médio (x-vector) dos trechos mais longos, no tamanho típico de um só:
    a média de vetores parecidos encolhe um pouco (o mesmo cuidado do perfil)."""
    import mlx.core as mx

    picked = sorted(clips, key=lambda c: -len(c.samples))[:limit]
    embs = [model.extract_speaker_embedding(mx.array(c.samples)).reshape(-1).astype(mx.float32) for c in picked]
    stack = mx.stack(embs)
    mean = stack.mean(axis=0)
    mean = mean * (mx.linalg.norm(stack, axis=-1).mean() / mx.linalg.norm(mean))
    mx.eval(mean)
    return mean


def encode_codes(model, clip: Clip):
    """Os 16 códigos de cada quadro de 80 ms: [T, 16]."""
    import mlx.core as mx

    codes = model.speech_tokenizer.encode(mx.array(clip.samples)[None, None, :])  # [1, 16, T]
    codes = codes[0].T.astype(mx.int32)
    mx.eval(codes)
    return codes


def language_id(model, language: str) -> int | None:
    ids = model.config.talker_config.codec_language_id or {}
    return ids.get(language.lower())


# Entrada do talker (igual a Model._prepare_generation_inputs + os quadros) ----------


def build_embeds(model, text_ids, codes, spk, lang: int | None):
    """Prefixo da geração com o falante `spk` e, depois dele, os quadros de áudio.
    Devolve (entrada [1, L, H], posição do 1º quadro)."""
    import mlx.core as mx

    cfg = model.config
    tcfg = cfg.talker_config
    talker = model.talker
    codec = talker.get_input_embeddings()
    text = talker.get_text_embeddings()

    text_embed = talker.text_projection(text(text_ids))  # [1, n, H]
    tts = talker.text_projection(text(mx.array([[cfg.tts_bos_token_id, cfg.tts_eos_token_id, cfg.tts_pad_token_id]])))
    tts_bos, tts_eos, tts_pad = tts[:, 0:1], tts[:, 1:2], tts[:, 2:3]

    if lang is None:
        prefill = [tcfg.codec_nothink_id, tcfg.codec_think_bos_id, tcfg.codec_think_eos_id]
    else:
        prefill = [tcfg.codec_think_id, tcfg.codec_think_bos_id, lang, tcfg.codec_think_eos_id]
    codec_prefix = codec(mx.array([prefill]))
    suffix = codec(mx.array([[tcfg.codec_pad_id, tcfg.codec_bos_id]]))
    codec_embed = mx.concatenate([codec_prefix, spk.astype(codec_prefix.dtype).reshape(1, 1, -1), suffix], axis=1)

    hidden = text_embed.shape[-1]
    pads = mx.broadcast_to(tts_pad, (1, codec_embed.shape[1] - 2, hidden))
    combined = mx.concatenate([pads, tts_bos], axis=1) + codec_embed[:, :-1]
    full_text = mx.concatenate([text_embed[:, 3:-5], tts_eos], axis=1)
    prefix = mx.concatenate(
        [text_embed[:, :3], combined, full_text + suffix[:, :1], tts_pad + suffix[:, 1:]],
        axis=1,
    )

    # Quadro t: soma das 16 tabelas de código + texto já esgotado (tts_pad).
    frames = codec(codes[None, :, 0])
    for i in range(1, codes.shape[1]):
        frames = frames + talker.code_predictor.codec_embedding[i - 1](codes[None, :, i])
    frames = frames + tts_pad
    return mx.concatenate([prefix, frames], axis=1), prefix.shape[1]


def loss_fn(model, text_ids, codes, spk, lang):
    """Perda do talker (1º código de cada quadro e o fim) + 0,3 x a dos outros 15."""
    import mlx.core as mx
    import mlx.nn as nn

    talker = model.talker
    tcfg = model.config.talker_config
    embeds, start = build_embeds(model, text_ids, codes, spk, lang)
    hidden = talker.model(embeds)  # máscara causal automática
    T = codes.shape[0]
    # A posição start-1+t prevê o 1º código do quadro t; a última prevê o fim.
    h = hidden[:, start - 1 : start + T]
    logits = talker.codec_head(h)[0].astype(mx.float32)
    targets = mx.concatenate([codes[:, 0], mx.array([tcfg.codec_eos_token_id], dtype=mx.int32)])
    talker_loss = nn.losses.cross_entropy(logits, targets, reduction="mean")

    # Preditor: [estado que previu o 1º código, código 0, códigos 1..14] -> códigos 1..15.
    cp = talker.code_predictor
    ctx = h[0, :T][:, None, :]  # [T, 1, H]
    parts = [ctx, talker.get_input_embeddings()(codes[:, 0:1])]
    for i in range(1, codes.shape[1] - 1):
        parts.append(cp.codec_embedding[i - 1](codes[:, i : i + 1]))
    x = mx.concatenate(parts, axis=1)  # [T, 16, H]
    if cp.small_to_mtp_projection is not None:
        x = cp.small_to_mtp_projection(x)
    out = cp.model(x)  # [T, 16, Hc]
    sub = []
    for k in range(1, codes.shape[1]):
        lg = cp.lm_head[k - 1](out[:, k]).astype(mx.float32)
        sub.append(nn.losses.cross_entropy(lg, codes[:, k], reduction="mean"))
    sub_loss = mx.stack(sub).mean()
    return talker_loss + SUB_TALKER_WEIGHT * sub_loss


# LoRA ----------------------------------------------------------------------------

LORA_TARGETS = ("q_proj", "k_proj", "v_proj", "o_proj", "gate_proj", "up_proj", "down_proj")


@functools.lru_cache(maxsize=1)
def _lora_class():
    import mlx.core as mx
    import mlx.nn as nn

    class LoRALinear(nn.Module):
        def __init__(self, base, rank: int, alpha: float):
            super().__init__()
            out_dims, in_dims = base.weight.shape
            self.base = base
            s = 1 / math.sqrt(in_dims)
            self.lora_a = mx.random.uniform(-s, s, (in_dims, rank)).astype(mx.float32)
            self.lora_b = mx.zeros((rank, out_dims), dtype=mx.float32)
            self.scale = alpha / rank

        def __call__(self, x):
            y = self.base(x)
            z = (x.astype(mx.float32) @ self.lora_a) @ self.lora_b
            return y + (self.scale * z).astype(y.dtype)

        def fused(self):
            w = self.base.weight
            delta = (self.scale * (self.lora_a @ self.lora_b)).T.astype(w.dtype)
            out_dims, in_dims = w.shape
            has_bias = "bias" in self.base
            lin = nn.Linear(in_dims, out_dims, bias=has_bias)
            lin.weight = w + delta
            if has_bias:
                lin.bias = self.base.bias
            return lin

    return LoRALinear


def _lora_layers(model):
    talker = model.talker
    return list(talker.model.layers) + list(talker.code_predictor.model.layers)


def add_lora(model, rank: int, alpha: float) -> None:
    LoRALinear = _lora_class()
    for layer in _lora_layers(model):
        for block in (layer.self_attn, layer.mlp):
            for name in LORA_TARGETS:
                if name in block:
                    setattr(block, name, LoRALinear(getattr(block, name), rank, alpha))


def fuse_lora(model) -> None:
    LoRALinear = _lora_class()
    for layer in _lora_layers(model):
        for block in (layer.self_attn, layer.mlp):
            for name in LORA_TARGETS:
                if name in block and isinstance(block[name], LoRALinear):
                    setattr(block, name, block[name].fused())


def lora_weights(model) -> dict:
    from mlx.utils import tree_flatten

    return {k: v for k, v in tree_flatten(model.trainable_parameters()) if "lora_" in k}


# Treino -------------------------------------------------------------------------


@dataclass
class Progress:
    status: str = "queued"  # queued | preparing | training | saving | done | failed | canceled
    variant: str = ""
    step: int = 0
    steps: int = 0
    epoch: int = 0
    epochs: int = 0
    loss: float | None = None
    val_loss: float | None = None
    clips: int = 0
    minutes: float = 0.0
    started_at: float = 0.0
    finished_at: float | None = None
    eta_s: float | None = None
    peak_gb: float | None = None
    size_mb: float | None = None
    error: str | None = None
    history: list[dict] = field(default_factory=list)


def _set_trainable(model, variant: Variant) -> None:
    import mlx.core as mx
    from mlx.utils import tree_map

    model.freeze()
    if variant.lora:
        add_lora(model, variant.rank, variant.alpha)
        for layer in _lora_layers(model):
            for block in (layer.self_attn, layer.mlp):
                for name in LORA_TARGETS:
                    if name in block:
                        block[name].unfreeze(keys=["lora_a", "lora_b"], recurse=False)
        return
    talker = model.talker
    talker.unfreeze()
    # A tabela de texto (151 mil linhas) fica como está: não ajuda a voz e dobra a memória.
    talker.model.text_embedding.freeze()
    # Pesos treináveis em float32: com taxa 1e-5 o passo some no arredondamento do bf16.
    talker.update(tree_map(lambda a: a.astype(mx.float32), talker.trainable_parameters()))


def _optimizer(variant: Variant, trainable: int, updates: int):
    import mlx.optimizers as optim

    if not variant.lora and trainable > 800_000_000:
        # O 1.7B completo não cabe com o AdamW (dois estados por peso) em 24 GB.
        return optim.Adafactor(learning_rate=variant.lr, relative_step=False, scale_parameter=False)
    # Aquece em 5% dos passos e desce em cosseno até um décimo da taxa.
    warm = max(1, updates // 20)
    lr = optim.join_schedules(
        [
            optim.linear_schedule(variant.lr / 10, variant.lr, warm),
            optim.cosine_decay(variant.lr, max(1, updates - warm), variant.lr / 10),
        ],
        [warm],
    )
    return optim.AdamW(learning_rate=lr, weight_decay=0.01)


def load_base(variant: Variant):
    from mlx_audio.tts.utils import load_model

    model = load_model(variant.base)
    if model.speaker_encoder is None or model.speech_tokenizer is None or not model.speech_tokenizer.has_encoder:
        raise RuntimeError(f"{variant.base} precisa ser um modelo Base com codificador de fala")
    return model


def train(
    voice: str,
    variant_name: str,
    clips: list[Clip],
    language: str = "portuguese",
    on_progress: Callable[[Progress], None] | None = None,
    should_stop: Callable[[], bool] | None = None,
    model=None,
    seed: int = 1234,
    accum: int = 8,
) -> Progress:
    """Treina uma variante e salva em voice_dir(voice, variant). `model` serve para os
    testes (um modelo pequeno já carregado)."""
    import mlx.core as mx
    import mlx.nn as nn
    from mlx.utils import tree_flatten

    variant = VARIANTS[variant_name]
    p = Progress(status="preparing", variant=variant_name, started_at=time.time(), epochs=variant.epochs)

    def report():
        if on_progress:
            on_progress(p)

    report()
    clips = usable(clips)
    p.clips, p.minutes = len(clips), round(total_minutes(clips), 1)
    if p.minutes < MIN_TOTAL_MINUTES and model is None:
        raise ValueError(f"precisa de pelo menos {MIN_TOTAL_MINUTES:.0f} min de fala com transcrição (tem {p.minutes})")
    if model is None:
        model = load_base(variant)
    report()

    lang = language_id(model, language)
    spk = mean_speaker(model, clips)
    rnd = random.Random(seed)
    data = []
    for c in clips:
        if should_stop and should_stop():
            p.status = "canceled"
            report()
            return p
        chat = f"<|im_start|>assistant\n{c.text.strip()}<|im_end|>\n<|im_start|>assistant\n"
        ids = mx.array(model.tokenizer.encode(chat))[None, :]
        data.append((ids, encode_codes(model, c)))
    rnd.shuffle(data)
    n_val = max(1, len(data) // 20) if len(data) >= 10 else 0
    val, data = data[:n_val], data[n_val:]

    mx.random.seed(seed)
    _set_trainable(model, variant)
    trainable = sum(v.size for _, v in tree_flatten(model.trainable_parameters()))
    opt = _optimizer(variant, trainable, variant.epochs * math.ceil(len(data) / accum))

    loss_and_grad = nn.value_and_grad(model, lambda m, ids, codes: loss_fn(m, ids, codes, spk, lang))

    p.status = "training"
    p.steps = variant.epochs * len(data)
    try:
        mx.reset_peak_memory()
    except AttributeError:
        pass
    t0 = time.time()
    grads = None
    pending = 0
    for epoch in range(variant.epochs):
        p.epoch = epoch + 1
        rnd.shuffle(data)
        running = []
        for ids, codes in data:
            if should_stop and should_stop():
                p.status = "canceled"
                report()
                return p
            loss, g = loss_and_grad(model, ids, codes)
            grads = g if grads is None else _tree_add(grads, g)
            pending += 1
            if pending == accum:
                _apply(opt, model, grads, pending)
                grads, pending = None, 0
            mx.eval(loss, model.trainable_parameters())
            running.append(loss.item())
            p.step += 1
            if p.step % 5 == 0 or p.step == p.steps:
                p.loss = round(float(np.mean(running[-20:])), 4)
                rate = (time.time() - t0) / p.step
                p.eta_s = round(rate * (p.steps - p.step))
                p.peak_gb = _peak_gb()
                report()
        if grads is not None:
            _apply(opt, model, grads, pending)
            grads, pending = None, 0
        if val:
            vl = [loss_fn(model, ids, codes, spk, lang).item() for ids, codes in val]
            p.val_loss = round(float(np.mean(vl)), 4)
        p.history.append({"epoch": p.epoch, "loss": p.loss, "val_loss": p.val_loss, "s": round(time.time() - t0)})
        report()

    p.status = "saving"
    report()
    out = voice_dir(voice, variant_name)
    p.size_mb = save(model, variant, spk, out, language)
    p.status = "done"
    p.finished_at = time.time()
    p.eta_s = 0
    p.peak_gb = _peak_gb()
    (out / "progress.json").write_text(json.dumps(asdict(p), ensure_ascii=False, indent=1))
    report()
    return p


def _tree_add(a, b):
    from mlx.utils import tree_map

    return tree_map(lambda x, y: x + y, a, b)


def _apply(opt, model, grads, n):
    import mlx.optimizers as optim
    from mlx.utils import tree_map

    if n > 1:
        grads = tree_map(lambda g: g / n, grads)
    grads, _ = optim.clip_grad_norm(grads, 1.0)
    opt.update(model, grads)


def _peak_gb() -> float | None:
    import mlx.core as mx

    try:
        return round(mx.get_peak_memory() / 1e9, 1)
    except AttributeError:
        return None


# Salvar e carregar ----------------------------------------------------------------


def _base_path(repo: str) -> Path:
    p = Path(repo).expanduser()
    if p.exists():
        return p
    from huggingface_hub import snapshot_download

    return Path(snapshot_download(repo))


def _custom_config(base: Path, language: str, quant_bits: int) -> dict:
    cfg = json.loads((base / "config.json").read_text())
    cfg["tts_model_type"] = "custom_voice"
    talker = cfg.setdefault("talker_config", {})
    talker["spk_id"] = {SPEAKER: SPEAKER_ROW}
    talker["spk_is_dialect"] = {SPEAKER: False}
    cfg.pop("speaker_encoder_config", None)
    cfg.pop("quantization", None)
    cfg.pop("quantization_config", None)
    if quant_bits:
        cfg["quantization"] = {"group_size": 64, "bits": quant_bits}
    return cfg


def _quantize(model, quant_bits: int) -> None:
    import mlx.nn as nn

    if not quant_bits:
        return
    nn.quantize(
        model,
        group_size=64,
        bits=quant_bits,
        class_predicate=lambda path, m: hasattr(m, "to_quantized")
        and m.weight.shape[-1] % 64 == 0
        and model.model_quant_predicate(path, m),
    )


def _set_speaker_row(model, spk) -> None:
    import mlx.core as mx

    table = model.talker.model.codec_embedding
    w = table.weight
    rows = mx.arange(w.shape[0])[:, None]
    table.weight = mx.where(rows == SPEAKER_ROW, spk.astype(w.dtype)[None, :], w)


def save(model, variant: Variant, spk, out: Path, language: str) -> float:
    """LoRA: só os adaptadores e o timbre. Completo: o modelo inteiro, já com o falante
    gravado, no formato que o mlx-audio carrega. Devolve o tamanho em MB."""
    import mlx.core as mx
    from mlx.utils import tree_flatten, tree_map

    tmp = out.with_name(out.name + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir(parents=True)
    meta = {
        "variant": variant.name,
        "base": variant.base,
        "lora": variant.lora,
        "rank": variant.rank,
        "alpha": variant.alpha,
        "language": language,
        "speaker": SPEAKER,
        "bits": bits(),
        "created_at": time.time(),
    }
    if variant.lora:
        weights = lora_weights(model)
        weights["speaker_embedding"] = spk.astype(mx.float32)
        mx.save_safetensors(str(tmp / "adapters.safetensors"), weights)
    else:
        base = _base_path(variant.base)
        talker = model.talker
        talker.update(tree_map(lambda a: a.astype(mx.bfloat16), talker.parameters()))
        _set_speaker_row(model, spk)
        _quantize(model, bits())
        weights = {f"talker.{k}": v for k, v in tree_flatten(model.talker.parameters())}
        mx.save_safetensors(str(tmp / "model.safetensors"), weights)
        (tmp / "config.json").write_text(json.dumps(_custom_config(base, language, bits()), indent=2, ensure_ascii=False))
        for f in base.iterdir():
            if f.name in ("config.json", "README.md") or f.name.startswith("model") or f.name.startswith("."):
                continue
            # O tokenizador de fala é o mesmo do modelo base: um atalho em vez de 650 MB.
            dest = tmp / f.name
            if f.is_dir():
                dest.symlink_to(f.resolve(), target_is_directory=True)
            else:
                shutil.copy2(f.resolve(), dest)
    (tmp / "multua.json").write_text(json.dumps(meta, indent=1, ensure_ascii=False))
    shutil.rmtree(out, ignore_errors=True)
    tmp.rename(out)
    return round(sum(f.stat().st_size for f in out.iterdir() if f.is_file()) / 1e6, 1)


def meta(path: Path) -> dict | None:
    f = path / "multua.json"
    if not f.exists():
        return None
    return json.loads(f.read_text())


def load_tuned(path: Path):
    """Modelo pronto para falar com voice="eu". LoRA: base + adaptadores fundidos e
    quantizados na memória (alguns segundos)."""
    import mlx.core as mx
    from mlx_audio.tts.utils import load_model

    m = meta(path)
    if m is None:
        raise FileNotFoundError(f"sem voz treinada em {path}")
    if not m["lora"]:
        return load_model(path)
    model = load_model(m["base"])
    weights = mx.load(str(path / "adapters.safetensors"))
    spk = weights.pop("speaker_embedding")
    add_lora(model, m["rank"], m["alpha"])
    model.load_weights(list(weights.items()), strict=False)
    fuse_lora(model)
    _set_speaker_row(model, spk)
    cfg = model.config
    cfg.tts_model_type = "custom_voice"
    cfg.talker_config.spk_id = {SPEAKER: SPEAKER_ROW}
    cfg.talker_config.spk_is_dialect = {SPEAKER: False}
    model.supported_speakers = [SPEAKER]
    model.speaker_encoder = None
    _quantize(model, int(m.get("bits", bits())))
    mx.eval(model.parameters())
    return model


def trained(voice: str) -> dict[str, dict]:
    """Variantes já treinadas desta voz, com o resumo do treino."""
    out = {}
    for name in VARIANTS:
        d = voice_dir(voice, name)
        m = meta(d)
        if m is None:
            continue
        prog = d / "progress.json"
        if prog.exists():
            m["progress"] = json.loads(prog.read_text())
        out[name] = m
    return out


def remove(voice: str, variant: str) -> None:
    shutil.rmtree(voice_dir(voice, variant), ignore_errors=True)


# Fila (um treino por vez) ------------------------------------------------------------


class Jobs:
    """Treinos em segundo plano, um por vez: dois juntos não cabem na memória do Air."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._queue: list[tuple[str, str, list[Clip], str]] = []
        self._state: dict[tuple[str, str], Progress] = {}
        self._cancel: set[tuple[str, str]] = set()
        self._worker: threading.Thread | None = None
        self.before_train: Callable[[], None] | None = None

    def submit(self, voice: str, variants: list[str], clips: list[Clip], language: str = "portuguese") -> None:
        for v in variants:
            if v not in VARIANTS:
                raise ValueError(f"variante desconhecida: {v}")
        with self._lock:
            for v in variants:
                key = (voice, v)
                if key in self._state and self._state[key].status in ("queued", "preparing", "training", "saving"):
                    continue
                self._cancel.discard(key)
                self._state[key] = Progress(variant=v, epochs=VARIANTS[v].epochs)
                self._queue.append((voice, v, clips, language))
            if self._worker is None or not self._worker.is_alive():
                self._worker = threading.Thread(target=self._run, daemon=True, name="multua-finetune")
                self._worker.start()

    def cancel(self, voice: str, variant: str) -> None:
        with self._lock:
            self._cancel.add((voice, variant))
            self._queue = [q for q in self._queue if (q[0], q[1]) != (voice, variant)]
            p = self._state.get((voice, variant))
            if p and p.status == "queued":
                p.status = "canceled"

    def status(self, voice: str) -> dict[str, dict]:
        with self._lock:
            live = {v: asdict(p) for (k, v), p in self._state.items() if k == voice}
        done = trained(voice)
        out: dict[str, dict] = {}
        for name in VARIANTS:
            if name in live and live[name]["status"] not in ("done",):
                out[name] = live[name]
            elif name in done:
                out[name] = {**done[name].get("progress", {}), "status": "done"}
            elif name in live:
                out[name] = live[name]
            else:
                out[name] = {"status": "none", "variant": name}
        return out

    def busy(self) -> bool:
        with self._lock:
            return any(p.status in ("preparing", "training", "saving") for p in self._state.values())

    def _run(self) -> None:
        import gc

        while True:
            with self._lock:
                if not self._queue:
                    return
                voice, variant, clips, language = self._queue.pop(0)
            key = (voice, variant)
            if self.before_train:
                try:
                    self.before_train()
                except Exception:  # noqa: BLE001
                    pass

            def update(p: Progress, key=key) -> None:
                with self._lock:
                    self._state[key] = Progress(**{**asdict(p), "history": list(p.history)})

            try:
                train(voice, variant, clips, language, on_progress=update, should_stop=lambda k=key: k in self._cancel)
            except Exception as e:  # noqa: BLE001
                with self._lock:
                    p = self._state.get(key) or Progress(variant=variant)
                    p.status, p.error, p.finished_at = "failed", str(e)[:300], time.time()
                    self._state[key] = p
            finally:
                gc.collect()
                try:
                    import mlx.core as mx

                    mx.clear_cache()
                except Exception:  # noqa: BLE001
                    pass


# Comparação ---------------------------------------------------------------------------

COMPARE_SENTENCES = [
    "Oi! Tudo bem com você? Faz tempo que a gente não conversa.",
    "Olha, eu acho que dá para resolver isso ainda hoje, mas preciso ver os números antes.",
    "Sério? Não acredito que deu certo de primeira!",
    "Amanhã cedo eu passo aí, umas nove e meia, pode ser?",
]


def similarity(a: np.ndarray, b: np.ndarray) -> float:
    a = a.reshape(-1).astype(np.float64)
    b = b.reshape(-1).astype(np.float64)
    return float(a @ b / (np.linalg.norm(a) * np.linalg.norm(b) + 1e-9))


def word_error_rate(ref: str, hyp: str) -> float:
    import re
    import unicodedata

    def words(s: str) -> list[str]:
        s = unicodedata.normalize("NFKD", s.lower())
        s = "".join(ch for ch in s if not unicodedata.combining(ch))
        return re.findall(r"[a-z0-9]+", s)

    r, h = words(ref), words(hyp)
    if not r:
        return 0.0
    d = list(range(len(h) + 1))
    for i in range(1, len(r) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(h) + 1):
            cur = d[j]
            d[j] = min(d[j] + 1, d[j - 1] + 1, prev + (r[i - 1] != h[j - 1]))
            prev = cur
    return round(d[len(h)] / len(r), 3)


# Linha de comando (testes no Mac) ------------------------------------------------------


def _cli() -> None:
    """python -m multua_inference.finetune --jsonl trechos.jsonl --variant 0.6b-lora --voice teste
    Cada linha do jsonl: {"audio": "caminho.wav", "text": "transcrição"}. Com --say,
    só fala as frases de teste na voz já treinada e salva WAVs ao lado."""
    import argparse

    import soundfile as sf

    ap = argparse.ArgumentParser()
    ap.add_argument("--jsonl")
    ap.add_argument("--variant", default="0.6b-lora", choices=sorted(VARIANTS))
    ap.add_argument("--voice", default="teste")
    ap.add_argument("--epochs", type=int)
    ap.add_argument("--say", action="store_true")
    args = ap.parse_args()
    if args.epochs:
        v = VARIANTS[args.variant]
        VARIANTS[args.variant] = Variant(v.name, v.size, v.lora, v.lr, args.epochs, v.rank, v.alpha)
    out = voice_dir(args.voice, args.variant)
    if not args.say:
        from .backends import Audio
        from .clean import clean
        from .live import _resample, _trim

        clips = []
        for line in open(args.jsonl, encoding="utf-8"):
            item = json.loads(line)
            data, sr = sf.read(item["audio"], dtype="float32", always_2d=True)
            a = _resample(clean(_trim(Audio(data.mean(axis=1), sr))), 24000)
            clips.append(Clip(a.samples.astype(np.float32), item["text"]))

        def show(p: Progress) -> None:
            print(
                f"[{p.status}] passo {p.step}/{p.steps} época {p.epoch}/{p.epochs} perda {p.loss} "
                f"val {p.val_loss} falta {p.eta_s}s pico {p.peak_gb} GB",
                flush=True,
            )

        p = train(args.voice, args.variant, clips, on_progress=show)
        print(json.dumps(asdict(p), ensure_ascii=False, indent=1))
    t = time.time()
    model = load_tuned(out)
    print(f"carregou em {time.time() - t:.1f}s", flush=True)
    lang = (meta(out) or {}).get("language", "portuguese")
    for i, text in enumerate(COMPARE_SENTENCES):
        t = time.time()
        first = None
        parts = []
        for r in model.generate(text=text, voice=SPEAKER, lang_code=lang, stream=True, streaming_interval=0.32):
            if r.audio is None:
                continue
            first = first or time.time() - t
            parts.append(np.asarray(r.audio, dtype=np.float32).reshape(-1))
        audio = np.concatenate(parts)
        took = time.time() - t
        path = out / f"frase-{i + 1}.wav"
        sf.write(path, audio, 24000)
        print(f"{path} 1º trecho {first:.2f}s, RTF {took / (len(audio) / 24000):.2f}", flush=True)


if __name__ == "__main__":
    _cli()
