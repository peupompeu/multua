import base64
import io
import shutil

import numpy as np
import pytest
import soundfile as sf
from fastapi.testclient import TestClient
from PIL import Image

from multua_inference import marking
from multua_inference.app import app

client = TestClient(app)


def wav_b64() -> str:
    buf = io.BytesIO()
    sf.write(buf, (0.1 * np.sin(np.linspace(0, 600, 24000))).astype(np.float32), 24000, format="WAV")
    return base64.b64encode(buf.getvalue()).decode()


def png_b64() -> str:
    buf = io.BytesIO()
    Image.new("RGB", (64, 64), "white").save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode()


def test_health():
    r = client.get("/health").json()
    assert r["backend"] == "stub" and r["modalities"]["voice"]


def test_voice_is_marked():
    r = client.post("/v1/voice", json={"text": "bom dia", "ref_audio_b64": wav_b64(), "clone_id": "c1"})
    assert r.status_code == 200
    data = base64.b64decode(r.json()["data_b64"])
    assert data[:4] == b"RIFF" and b"multua" in data
    audio, sr = sf.read(io.BytesIO(data))
    assert sr == 24000 and len(audio) > 0


def test_third_party_voice_is_marked_as_in_app_demo():
    r = client.post("/v1/voice", json={"text": "oi", "ref_audio_b64": wav_b64(), "clone_id": "c1", "voice_owner": "Ana Souza"})
    assert r.status_code == 200
    data = base64.b64decode(r.json()["data_b64"])
    assert "Ana Souza".encode() in data and b'"scope": "in_app_demo"' in data


def test_image_is_marked():
    r = client.post("/v1/image", json={"prompt": "eu na praia", "ref_images_b64": [png_b64()], "width": 256, "height": 256, "clone_id": "c1"})
    assert r.status_code == 200
    label = marking.read_png_label(base64.b64decode(r.json()["data_b64"]))
    assert label and '"clone_id": "c1"' in label


@pytest.mark.skipif(shutil.which("ffmpeg") is None, reason="sem ffmpeg")
def test_video():
    r = client.post("/v1/video", json={"text": "oi", "ref_audio_b64": wav_b64(), "face_b64": png_b64()})
    assert r.status_code == 200
    assert base64.b64decode(r.json()["data_b64"])[4:8] == b"ftyp"


def test_transcribe():
    r = client.post("/v1/transcribe", json={"audio_b64": wav_b64()})
    assert "1.0s" in r.json()["text"]


def solid_png(rgb) -> str:
    buf = io.BytesIO()
    Image.new("RGB", (64, 64), rgb).save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode()


def test_face_match_keeps_only_the_person():
    me = client.post("/v1/face/analyze", json={"image_b64": solid_png((200, 150, 128))}).json()["faces"]
    assert len(me) == 1
    r = client.post("/v1/face/match", json={
        "enrolled": [me[0]["embedding"]],
        "images_b64": [solid_png((200, 150, 30)), solid_png((20, 200, 128)), solid_png((0, 0, 0))],
    }).json()["results"]
    assert [x["match"] for x in r] == [True, False, False]
    assert r[2]["faces"] == 0


def test_handwriting_writes_with_the_persons_letter():
    import sys
    from pathlib import Path

    sys.path.insert(0, str(Path(__file__).parent))
    from hw_fixture import TEXT, sample_image

    buf = io.BytesIO()
    sample_image().save(buf, format="PNG")
    r = client.post("/v1/handwriting", json={
        "samples": [{"image_b64": base64.b64encode(buf.getvalue()).decode(), "transcript": TEXT}],
        "text": "Amanhã cedo vou passar na padaria.",
        "finish": "digitalizacao",
        "clone_id": "c1",
    })
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["mime"] == "image/png"
    page = Image.open(io.BytesIO(base64.b64decode(body["data_b64"])))
    assert page.info.get("multua:synthetic")
    rep = body["report"]
    assert "ã" in rep["improvised"] and "A" in rep["missing"]
    assert rep["counts"]["a"] >= 10 and rep["warnings"] == []
    assert body.get("comparison_b64")


def test_handwriting_profile_reads_lines_words_and_letters():
    import sys
    from pathlib import Path

    import numpy as np

    sys.path.insert(0, str(Path(__file__).parent))
    from hw_fixture import TEXT, sample_image

    from multua_inference.handwriting import Sample, build_profile
    from multua_inference.handwriting.extract import XH

    prof = build_profile([Sample(sample_image(), TEXT)])
    assert len(prof.words) == len(TEXT.split())
    assert 4 <= prof.stats["slant"] <= 14  # a amostra foi inclinada em 10 graus
    assert prof.stats["line_gap"] > 2
    # Cada "o" recortado tem mais ou menos a altura-x de trabalho.
    hs = [np.count_nonzero(g.mask.max(axis=1) > 0.3) for g in prof.glyphs["o"]]
    assert XH * 0.7 <= float(np.median(hs)) <= XH * 1.4


def test_speak_returns_wav_and_checks_voice():
    r = client.post("/v1/speak", json={"text": "Oi, tudo bem?"})
    assert r.status_code == 200 and r.json()["mime"] == "audio/wav"
    data, sr = sf.read(io.BytesIO(base64.b64decode(r.json()["data_b64"])))
    assert sr == 24000 and len(data) > 1000
    assert client.post("/v1/speak", json={"text": "oi", "voice": "af_bella"}).status_code == 422


def test_pronounce_stresses_mul():
    from multua_inference.app import pronounce

    assert pronounce("Eu sou o Multua. MULTUA!") == "Eu sou o Múwtua. Múwtua!"
    assert pronounce("multuação") == "multuação"


def test_live_say_caches_reference_per_voice_key():
    buf = io.BytesIO()
    sf.write(buf, np.zeros(16000, dtype=np.float32) + 0.01, 16000, format="WAV")
    ref = base64.b64encode(buf.getvalue()).decode()
    assert client.post("/v1/live/say", json={"text": "Oi.", "voice_key": "k-nova"}).status_code == 409
    first = client.post("/v1/live/say", json={"text": "Oi, sou eu.", "voice_key": "k1", "ref_audio_b64": ref})
    assert first.status_code == 200 and first.json()["mime"] == "audio/wav"
    again = client.post("/v1/live/say", json={"text": "E agora sem referência.", "voice_key": "k1"})
    assert again.status_code == 200
    assert client.get("/health").json()["live"]["engine"] == "backend"


def test_live_stream_returns_pcm_chunks():
    buf = io.BytesIO()
    sf.write(buf, np.zeros(16000, dtype=np.float32) + 0.01, 16000, format="WAV")
    ref = base64.b64encode(buf.getvalue()).decode()
    assert client.post("/v1/live/stream", json={"text": "Oi.", "voice_key": "s-nova"}).status_code == 409
    r = client.post("/v1/live/stream", json={"text": "Oi, sou eu.", "voice_key": "s1", "ref_audio_b64": ref})
    assert r.status_code == 200 and r.headers["x-sample-rate"] == "24000"
    assert len(r.content) > 1000 and len(r.content) % 2 == 0


def test_live_reference_from_several_clips():
    from multua_inference.app import live

    def clip(seconds, sr=16000):
        b = io.BytesIO()
        t = np.arange(int(sr * seconds)) / sr
        sig = np.concatenate([np.zeros(sr // 2), 0.3 * np.sin(2 * np.pi * 200 * t), np.zeros(sr // 2)])
        sf.write(b, sig.astype(np.float32), sr, format="WAV")
        return base64.b64encode(b.getvalue()).decode()

    refs = [{"audio_b64": clip(4), "text": "Sério?"}, {"audio_b64": clip(5), "text": "Que demais!"},
            {"audio_b64": clip(4), "text": "Esse não cabe."}]
    r = client.post("/v1/live/say", json={"text": "Oi.", "voice_key": "multi", "refs": refs})
    assert r.status_code == 200
    ref, text, _ = live._voices["multi"]
    assert ref.sr == 24000 and 9 < len(ref.samples) / 24000 < 10.5  # silêncios cortados, terceiro trecho fora
    assert text == "Sério? Que demais!"


def test_live_warmup_waits_for_idle_gpu(monkeypatch):
    import time

    from multua_inference import app as m

    loaded = []
    monkeypatch.setattr(m.live, "load", lambda: loaded.append(time.time()))
    monkeypatch.setattr(m, "IDLE_BEFORE_LIVE", 0.3)
    m.LAST_USE[0] = time.time()
    m._warm_all(["live"])
    assert loaded and loaded[0] - m.LAST_USE[0] >= 0.3
    assert m.WARM["live"] == "pronto"


def _tone(hz: float, secs: float) -> np.ndarray:
    t = np.arange(int(24000 * secs)) / 24000
    return (0.3 * np.sin(2 * np.pi * hz * t)).astype(np.float32)


def _fake_embed(a: np.ndarray) -> np.ndarray:
    # "Timbre" de brinquedo: quanto da energia está em 200 Hz e quanto em 600 Hz.
    f = np.abs(np.fft.rfft(a))
    hz = np.fft.rfftfreq(len(a), 1 / 24000)
    lo, hi = f[(hz > 150) & (hz < 250)].sum(), f[(hz > 550) & (hz < 650)].sum()
    r = lo / (lo + hi + 1e-9)
    return np.array([r, 1 - r, 1.0])


def test_speakers_split_owner_from_others():
    from multua_inference import speakers

    me, other = _tone(200, 3), _tone(600, 3)
    out = speakers.sort_clips(_fake_embed, np.array([0.5, 0.5, 1.0]), [me], [me, other, np.concatenate([me, other])])
    assert not out[0]["other"] and not out[0]["mixed"]
    assert out[1]["other"]
    assert out[2]["mixed"] and out[2]["own"][0][0] == 0
    # Sem trechos marcados, a voz que domina é a da pessoa.
    out = speakers.sort_clips(_fake_embed, np.array([0.5, 0.5, 1.0]), [], [me, me, other])
    assert [r["other"] for r in out] == [False, False, True]


def test_speakers_endpoint_returns_only_owner_audio_for_mixed(monkeypatch):
    import multua_inference.app as appmod
    from multua_inference.backends import Audio

    monkeypatch.setattr(appmod.live, "speaker_embedding", _fake_embed)
    monkeypatch.setattr(appmod, "_BACKGROUND", [np.array([0.5, 0.5, 1.0])])
    wav = lambda a: base64.b64encode(Audio(a, 24000).wav_bytes()).decode()  # noqa: E731
    me, other = _tone(200, 3), _tone(600, 3)
    r = client.post(
        "/v1/voice/speakers",
        json={"owner_b64": [wav(me)], "clips_b64": [wav(other), wav(np.concatenate([me, other]))]},
    )
    assert r.status_code == 200, r.text
    a, b = r.json()["clips"]
    assert a["other"] and "own_wav_b64" not in a
    assert b["mixed"] and len(base64.b64decode(b["own_wav_b64"])) < len(base64.b64decode(wav(np.concatenate([me, other]))))


def test_live_profile_averages_speaker_embeddings(tmp_path):
    import dataclasses

    torch = pytest.importorskip("torch")
    from multua_inference.backends import Audio
    from multua_inference.live import LiveVoice

    @dataclasses.dataclass
    class Item:
        ref_spk_embedding: torch.Tensor

    class Net:
        def extract_speaker_embedding(self, a, sr):
            return torch.full((4,), float(len(a)) / sr)

    class Inner:
        model = Net()

        def create_voice_clone_prompt(self, ref_audio, ref_text, x_vector_only_mode):
            return [Item(torch.full((4,), 2.0))]

    class Fast:
        model = Inner()

    live = LiveVoice(type("B", (), {"name": "stub"})())
    live.remember_profile("k", [Audio(_tone(200, 1.0), 24000), Audio(_tone(200, 3.0), 24000)])
    prompt = live._profile_prompt(Fast(), "k", tmp_path / "x.wav")
    # Timbres 1, 3 e o do trecho (2): a média fica no meio, com o tamanho médio.
    assert torch.allclose(prompt[0].ref_spk_embedding, torch.full((4,), 2.0), atol=0.1)
    assert live._profile_prompt(Fast(), "k", tmp_path / "x.wav") is prompt


def test_snr_tells_clean_speech_from_noise():
    from multua_inference import speakers

    # Fala com pausas: metade do tempo em silêncio.
    speech = np.concatenate([_tone(200, 1), np.zeros(24000, dtype=np.float32)] * 2)
    noise = np.random.default_rng(0).normal(0, 0.05, len(speech)).astype(np.float32)
    assert speakers.snr_db(speech + noise / 100) > 20
    assert speakers.snr_db(speech + noise) < 20


def test_evaluate_prefers_the_profile_closer_to_the_real_voice(monkeypatch):
    import multua_inference.app as appmod
    from multua_inference.backends import Audio

    monkeypatch.setattr(appmod.live, "speaker_embedding", _fake_embed)
    monkeypatch.setattr(appmod, "_BACKGROUND", [np.array([0.5, 0.5, 1.0])])
    # A "voz gerada" é o primeiro trecho do perfil.
    monkeypatch.setattr(appmod.live, "say", lambda key, text: Audio(appmod.live._profiles[key][0], 24000))
    wav = lambda a: base64.b64encode(Audio(a, 24000).wav_bytes()).decode()  # noqa: E731
    clips = [wav(_tone(600, 3)), wav(_tone(200, 3)), wav(_tone(200, 4))]
    before = len(appmod.live._voices)
    r = client.post("/v1/voice/evaluate", json={"clips_b64": clips, "profiles": [[0], [1]], "ruler": [2]})
    assert r.status_code == 200, r.text
    worse, better = r.json()["scores"]
    assert better > 0.9 > worse
    assert len(appmod.live._voices) == before
    assert client.post("/v1/voice/evaluate", json={"clips_b64": clips, "profiles": [[9]], "ruler": [2]}).status_code == 422
