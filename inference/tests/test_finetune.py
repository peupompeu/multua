"""Treino fino da voz: contas puras e rotas (sem MLX)."""

import json

import numpy as np
import pytest

from multua_inference import finetune as ft


def test_word_error_rate_ignores_case_accents_and_punctuation():
    assert ft.word_error_rate("Olá, tudo bem?", "ola tudo bem") == 0.0
    assert ft.word_error_rate("a b c d", "a x c") == 0.5


def test_usable_keeps_transcribed_clips_of_1_to_20_seconds():
    sr = 24000
    clips = [
        ft.Clip(np.zeros(sr // 2, np.float32), "curto"),
        ft.Clip(np.zeros(sr * 3, np.float32), "bom"),
        ft.Clip(np.zeros(sr * 3, np.float32), "  "),
        ft.Clip(np.zeros(sr * 25, np.float32), "longo"),
    ]
    assert [c.text for c in ft.usable(clips)] == ["bom"]


def test_voice_dir_is_safe(tmp_path, monkeypatch):
    monkeypatch.setenv("FINETUNE_DIR", str(tmp_path))
    assert ft.voice_dir("../../etc", "0.6b-lora") == tmp_path / "etc" / "0.6b-lora"


def test_routes_say_unavailable_off_mac():
    from fastapi.testclient import TestClient

    from multua_inference.app import app

    c = TestClient(app)
    r = c.get("/v1/voice/finetune/voz")
    assert r.status_code == 200
    assert r.json()["available"] is False
    assert set(r.json()["variants"]) == set(ft.VARIANTS)
    r = c.post("/v1/voice/finetune", json={"voice": "voz", "variants": ["0.6b-lora"], "clips": [{"audio_b64": "", "text": "oi"}]})
    assert r.status_code == 503
