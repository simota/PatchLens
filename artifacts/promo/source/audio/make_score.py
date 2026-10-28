"""Synthesize the PatchLens promo score (BGM + SFX) from src/timeline.json.

Everything is generated procedurally (no third-party samples), so the audio is license-clean.
Usage: python3 audio/make_score.py  -> public/audio/score.wav (48 kHz, stereo, 16-bit)
"""
import json, pathlib
import numpy as np
from scipy import signal
from scipy.io import wavfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
TL = json.loads((ROOT / "src/timeline.json").read_text())
SR = 48000
FPS = TL["fps"]
DUR = TL["duration"] / FPS
BEAT = 60 / TL["bpm"]
N = int(DUR * SR)
rng = np.random.default_rng(7)

L = np.zeros(N); R = np.zeros(N)

def t_(sec): return np.arange(int(sec * SR)) / SR
def env(n, a, d, sustain=0.0, curve=4.0):
    e = np.ones(n); na = max(1, int(a * SR)); e[:na] = np.linspace(0, 1, na)
    rest = n - na
    if rest > 0: e[na:] = sustain + (1 - sustain) * np.exp(-curve * np.arange(rest) / max(1, int(d * SR)))
    return e
def add(x, at, gain=1.0, pan=0.0):
    i = int(at * SR); x = x[: max(0, N - i)]
    if i >= N or len(x) == 0: return
    lg = gain * np.sqrt((1 - pan) / 2) * 1.414; rg = gain * np.sqrt((1 + pan) / 2) * 1.414
    L[i:i + len(x)] += x * lg; R[i:i + len(x)] += x * rg
def bp(x, lo, hi, order=2):
    sos = signal.butter(order, [lo, hi], btype="band", fs=SR, output="sos"); return signal.sosfilt(sos, x)
def lp(x, f, order=2):
    sos = signal.butter(order, f, btype="low", fs=SR, output="sos"); return signal.sosfilt(sos, x)
def hp(x, f, order=2):
    sos = signal.butter(order, f, btype="high", fs=SR, output="sos"); return signal.sosfilt(sos, x)
def midi(m): return 440 * 2 ** ((m - 69) / 12)

# ---------- instruments ----------
def kick():
    t = t_(0.45); f = 48 + 90 * np.exp(-t * 30)
    return np.sin(2 * np.pi * np.cumsum(f) / SR) * env(len(t), 0.002, 0.18, curve=3)
def clap():
    t = t_(0.25); n = rng.standard_normal(len(t)); return bp(n, 900, 3500) * env(len(t), 0.001, 0.06, curve=5)
def hat(open_=False):
    t = t_(0.2 if open_ else 0.06); n = rng.standard_normal(len(t)); return hp(n, 7000) * env(len(t), 0.001, 0.05 if open_ else 0.015, curve=5)
def pluck(freq, dur=0.35):
    t = t_(dur); x = signal.sawtooth(2 * np.pi * freq * t) * 0.6 + np.sin(2 * np.pi * freq * 2 * t) * 0.3
    return lp(x, 2600) * env(len(t), 0.003, 0.12, curve=4)
def bass(freq, dur):
    t = t_(dur); x = np.sin(2 * np.pi * freq * t) + 0.3 * signal.sawtooth(2 * np.pi * freq * t)
    return lp(x, 400) * env(len(t), 0.005, dur * 0.8, sustain=0.5, curve=2)
def pad(freqs, dur):
    t = t_(dur); x = np.zeros(len(t))
    for fq in freqs:
        for det in (-0.12, 0.0, 0.12):
            x += signal.sawtooth(2 * np.pi * fq * 2 ** (det / 12) * t + rng.uniform(0, 6))
    x = lp(x / (len(freqs) * 3), 1500)
    a = min(0.8, dur / 3); e = np.minimum(1, t / a) * np.minimum(1, (dur - t) / 0.6).clip(0, 1)
    return x * e
def bell(freq, dur=1.6):
    t = t_(dur); mod = np.sin(2 * np.pi * freq * 3.5 * t) * 2.0 * np.exp(-t * 3)
    return np.sin(2 * np.pi * freq * t + mod) * env(len(t), 0.002, 0.5, curve=3)

# ---------- harmony: Bm  G  D  A (2 beats per chord in groove, 4s cycle) ----------
CHORDS = [[59, 62, 66], [55, 59, 62], [62, 66, 69], [57, 61, 64]]
ROOTS = [47, 43, 50, 45]
def chord_at(beat): return (int(beat) // 2) % 4

sc = {k: (a / FPS, b / FPS) for k, (a, b) in TL["scenes"].items()}
groove_start, groove_end = sc["structure"][0], sc["cta"][0]

# hook/turn: drone + ticking pulse building tension
add(pad([midi(47), midi(54), midi(59)], sc["brand"][0] + 0.3) * 0.9, 0, 0.22)
for b in range(int(sc["brand"][0] / (BEAT / 2))):
    tt = b * BEAT / 2
    add(hat(), tt, 0.05 + 0.10 * tt / sc["brand"][0], pan=0.3 if b % 2 else -0.3)
for b in range(4, int(sc["brand"][0] / BEAT)):
    add(bass(midi(35), 0.3), b * BEAT, 0.25)

# brand: airy pad + bell motif
add(pad([midi(62), midi(66), midi(69), midi(74)], sc["structure"][0] - sc["brand"][0] + 0.8), sc["brand"][0], 0.28)
for i, m in enumerate([74, 78, 81, 86]):
    add(bell(midi(m)), sc["brand"][0] + 0.15 + i * BEAT / 2, 0.12, pan=-0.4 + i * 0.25)

# groove
b0 = int(round(groove_start / BEAT)); b1 = int(round(groove_end / BEAT))
for b in range(b0, b1):
    tt = b * BEAT; c = chord_at(b - b0)
    light = sc["handoff"][0] <= tt < sc["cta"][0]
    if not light or b % 2 == 0: add(kick(), tt, 0.85)
    if b % 2 == 1 and not light: add(clap(), tt, 0.25, pan=0.1)
    add(hat(), tt + BEAT / 2, 0.11, pan=0.35)
    add(hat(), tt + BEAT / 4, 0.04, pan=-0.35)
    add(bass(midi(ROOTS[c]), BEAT * 0.45), tt, 0.42)
    add(bass(midi(ROOTS[c]), BEAT * 0.4), tt + BEAT / 2, 0.30)
    for k in range(4):
        notes = CHORDS[c] + [CHORDS[c][0] + 12]
        add(pluck(midi(notes[(b * 4 + k) % 4] + 12)), tt + k * BEAT / 4, 0.07 if not light else 0.04, pan=0.5 * np.sin(b + k))
    if (b - b0) % 2 == 0:
        add(pad([midi(n) for n in CHORDS[c]], BEAT * 2 + 0.3), tt, 0.10)

# CTA: resolve on D major with a long tail
add(pad([midi(50), midi(62), midi(66), midi(69), midi(74)], DUR - sc["cta"][0]), sc["cta"][0], 0.30)
add(bass(midi(38), 2.5), sc["cta"][0], 0.5)
for i, m in enumerate([69, 74, 78, 81]):
    add(bell(midi(m), 2.4), sc["cta"][0] + 0.25 + i * 0.18, 0.10, pan=-0.3 + i * 0.2)

# ---------- SFX ----------
def sfx(kind, length=None):
    if kind in ("impact", "impact_soft"):
        t = t_(1.4); f = 30 + 70 * np.exp(-t * 8)
        boom = np.sin(2 * np.pi * np.cumsum(f) / SR) * env(len(t), 0.002, 0.6, curve=2.5)
        nz = lp(rng.standard_normal(len(t)), 2500) * env(len(t), 0.001, 0.15, curve=5)
        return (boom + nz * 0.5) * (0.5 if kind == "impact_soft" else 1.0)
    if kind == "scribble":
        t = t_(0.9); n = rng.standard_normal(len(t)); am = 0.5 + 0.5 * np.abs(np.sin(2 * np.pi * 9 * t + 3 * np.sin(2 * np.pi * 2 * t)))
        return bp(n, 1500, 5000) * am * env(len(t), 0.02, 0.7, sustain=0.6, curve=2) * 0.5
    if kind == "scribble_short":
        t = t_(0.5); n = rng.standard_normal(len(t))
        return bp(n, 2000, 6000) * env(len(t), 0.02, 0.4, sustain=0.5, curve=2) * 0.35
    if kind == "pop":
        t = t_(0.12); f = 700 + 900 * t / 0.12
        return np.sin(2 * np.pi * np.cumsum(f) / SR) * env(len(t), 0.002, 0.04, curve=5)
    if kind == "riser":
        d = (length or 30) / FPS; t = t_(d); n = rng.standard_normal(len(t))
        sweep = np.zeros(len(t)); seg = 2400
        for i in range(0, len(t), seg):
            fc = 400 + 6000 * (i / len(t)) ** 2
            sweep[i:i + seg] = bp(n[i:i + seg], fc * 0.7, min(fc * 1.3, 20000))
        tail = np.clip((d - t) / 0.12, 0, 1)
        return sweep * (t / d) ** 2 * 0.8 * tail
    if kind == "snap":
        t = t_(0.35); return (np.sin(2 * np.pi * 120 * t) * env(len(t), 0.001, 0.1, curve=4) + hp(rng.standard_normal(len(t)), 3000) * env(len(t), 0.0005, 0.01, curve=6))
    if kind == "whoosh":
        t = t_(0.5); n = rng.standard_normal(len(t)); e = np.sin(np.pi * t / 0.5) ** 2
        return bp(n, 600, 4000) * e * 0.5
    if kind == "chime":
        return sum(bell(midi(m), 1.8) for m in (86, 90, 93)) / 3
    if kind == "click":
        t = t_(0.05); return np.sin(2 * np.pi * 1800 * t) * env(len(t), 0.0005, 0.008, curve=6)
    if kind == "lock":
        t = t_(0.3)
        return (np.sin(2 * np.pi * 180 * t) * env(len(t), 0.001, 0.08, curve=4) * 0.8
                + np.sin(2 * np.pi * 360 * t) * env(len(t), 0.001, 0.03, curve=5) * 0.4
                + hp(rng.standard_normal(len(t)), 4000) * env(len(t), 0.0005, 0.006, curve=6) * 0.6)
    if kind == "shimmer":
        out = np.zeros(int(1.6 * SR))
        for i, m in enumerate((81, 86, 90, 93, 98)):
            b = bell(midi(m), 1.2); s0 = int(i * 0.06 * SR); out[s0:s0 + len(b)] += b[: len(out) - s0]
        return out * 0.5
    raise ValueError(kind)

GAIN = {"impact": 0.9, "impact_soft": 0.7, "scribble": 0.35, "scribble_short": 0.3, "pop": 0.32, "riser": 0.35, "snap": 1.1, "whoosh": 0.35,
        "chime": 0.25, "click": 0.22, "lock": 0.45, "shimmer": 0.22}
for e in TL["sfx"]:
    add(sfx(e["type"], e.get("len")), e["f"] / FPS, GAIN[e["type"]], pan=0.0)

# ---------- master ----------
fade = np.ones(N); fl = int(2.0 * SR); fade[-fl:] = np.linspace(1, 0, fl) ** 1.5
mix = np.stack([L, R], 1) * fade[:, None]
mix = hp(mix.T, 28).T
mix = np.tanh(mix * 1.4) / np.tanh(1.4)          # gentle soft-clip glue
mix *= 10 ** (-1.0 / 20) / np.max(np.abs(mix))    # peak -1 dBFS
out = ROOT / "public/audio/score.wav"
wavfile.write(out, SR, (mix * 32767).astype(np.int16))
print("wrote", out, f"{DUR:.2f}s peak={np.max(np.abs(mix)):.3f}")
