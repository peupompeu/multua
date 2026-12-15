"""Treino fino num Qwen3-TTS de brinquedo (pesos aleatórios, poucas dimensões): só
onde o MLX existe (Mac, ou o mlx de CPU)."""

import json

import numpy as np
import pytest

from multua_inference import finetune as ft

try:
    import mlx.core as mx
    import mlx_audio  # noqa: F401
except ImportError:  # fora do Mac (e sem o mlx de CPU), só as contas acima
    pytest.skip("sem MLX", allow_module_level=True)


def _tiny():
    from mlx_audio.tts.models.qwen3_tts.config import ModelConfig
    from mlx_audio.tts.models.qwen3_tts.qwen3_tts import Model

    cfg = ModelConfig(
        talker_config=dict(
            hidden_size=64, intermediate_size=128, num_hidden_layers=2, num_attention_heads=2,
            num_key_value_heads=1, head_dim=32, text_hidden_size=32, text_vocab_size=152000,
            rope_scaling={"interleaved": True, "mrope_section": [6, 5, 5], "rope_type": "default"},
            codec_language_id={"portuguese": 2070},
            code_predictor_config=dict(
                hidden_size=64, intermediate_size=128, num_hidden_layers=1, num_attention_heads=2,
                num_key_value_heads=1, head_dim=32, vocab_size=2048,
            ),
        ),
        speaker_encoder_config=dict(enc_dim=64, enc_channels=[32, 32, 32, 32, 96], enc_attention_channels=16, enc_se_channels=16),
    )
    m = Model(cfg)

    class Tok:
        def encode(self, s):
            return [151644, 77, 198] + [100 + ord(c) % 500 for c in s[:40]] + [151645, 198, 151644, 77, 198]

    m.tokenizer = Tok()
    mx.random.seed(0)
    mx.eval(m.parameters())
    return m


@pytest.fixture
def toy(monkeypatch, tmp_path):
    monkeypatch.setenv("FINETUNE_DIR", str(tmp_path))
    monkeypatch.setenv("FINETUNE_BITS", "0")
    rng = np.random.default_rng(0)
    codes = {}

    def enc(model, clip):
        k = id(clip)
        if k not in codes:
            codes[k] = mx.array(rng.integers(0, 2048, (len(clip.samples) // 1920, 16)), dtype=mx.int32)
        return codes[k]

    monkeypatch.setattr(ft, "encode_codes", enc)
    clips = [ft.Clip((rng.standard_normal(24000 * 2) * 0.1).astype(np.float32), f"frase {i}") for i in range(12)]
    return clips


def test_prefix_matches_generation(toy):
    m = _tiny()
    spk = m.talker.get_input_embeddings()(mx.array([[5]]))
    ids = mx.array(m.tokenizer.encode("<|im_start|>assistant\nola<|im_end|>\n<|im_start|>assistant\n"))[None]
    mine, start = ft.build_embeds(m, ids, mx.zeros((3, 16), dtype=mx.int32), spk, 2070)
    # Na geração, o falante "x" é a linha 5 da tabela.
    m.config.talker_config.spk_id = {"x": 5}
    gen, _, _ = m._prepare_generation_inputs("ola", language="portuguese", speaker="x")
    assert start == gen.shape[1]
    assert float(mx.abs(mine[:, :start] - gen).max()) == 0.0


@pytest.mark.parametrize("lora", [True, False])
def test_train_lowers_loss_and_saves(toy, monkeypatch, lora):
    name = "toy-lora" if lora else "toy-full"
    monkeypatch.setitem(ft.VARIANTS, name, ft.Variant(name, "0.6b", lora, lr=1e-2 if lora else 1e-3, epochs=3))
    m = _tiny()
    base = {k: v for k, v in __import__("mlx.utils", fromlist=["x"]).tree_flatten(m.parameters())}
    if not lora:
        # O completo copia os arquivos do modelo base para o lado dos pesos novos.
        basedir = ft.root_dir().parent / "base"
        (basedir / "speech_tokenizer").mkdir(parents=True)
        (basedir / "config.json").write_text(json.dumps({"model_type": "qwen3_tts", "talker_config": {}}))
        monkeypatch.setenv("FINETUNE_BASE_0_6B", str(basedir))
    p = ft.train("voz", name, toy, model=m, accum=2)
    assert p.status == "done"
    assert p.history[-1]["loss"] < p.history[0]["loss"]
    out = ft.voice_dir("voz", name)
    assert ft.meta(out)["lora"] is lora
    if lora:
        import mlx_audio.tts.utils as U

        def fake_load(path, *a, **k):
            fresh = _tiny()
            fresh.load_weights(list(base.items()))
            return fresh

        monkeypatch.setattr(U, "load_model", fake_load)
        loaded = ft.load_tuned(out)
        assert loaded.supported_speakers == [ft.SPEAKER]
        x = mx.random.normal((1, 5, 64))
        assert float(mx.abs(loaded.talker(x)[0] - m.talker(x)[0]).max()) < 1e-4
    else:
        cfg = json.loads((out / "config.json").read_text())
        assert cfg["tts_model_type"] == "custom_voice"
        assert cfg["talker_config"]["spk_id"] == {ft.SPEAKER: ft.SPEAKER_ROW}
        assert (out / "speech_tokenizer").is_symlink()
