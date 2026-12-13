import numpy as np

from multua_inference import clean as c
from multua_inference.backends import Audio


def test_clean_reduces_steady_noise_and_keeps_length():
    c._engine = None
    sr = 24000
    t = np.arange(sr * 2) / sr
    rng = np.random.default_rng(0)
    voice = 0.3 * np.sin(2 * np.pi * 220 * t) * (t > 0.5)
    noise = 0.02 * rng.standard_normal(len(t))
    out = c.clean(Audio((voice + noise).astype(np.float32), sr))
    assert len(out.samples) == len(t)
    if c.engine() != "off":
        # No trecho só de ruído, sobra bem menos chiado.
        assert np.std(out.samples[: sr // 4]) < 0.5 * np.std(noise[: sr // 4])


def test_clean_can_be_turned_off(monkeypatch):
    monkeypatch.setenv("VOICE_CLEAN", "0")
    c._engine = None
    a = Audio(np.ones(100, dtype=np.float32), 24000)
    assert c.clean(a) is a
    c._engine = None
