"""Render a quiet, short low-pass contact for the glass counter and volume preview."""
import math
import random
import struct
import wave
from pathlib import Path

RATE = 44100
OUT = Path(__file__).resolve().parents[1] / "macos/Tokenory/Resources/Assets.xcassets/HUDGlassTick.dataset/tick.wav"


def render():
    rng = random.Random(4242)
    samples = []
    fast = slow = smooth = 0.0
    for i in range(round(0.044 * RATE)):
        time = i / RATE
        fast += 0.27 * (rng.uniform(-1, 1) - fast)
        slow += 0.07 * (fast - slow)
        smooth += 0.30 * (fast - slow - smooth)
        samples.append(smooth * min(1, time / 0.0012) * math.exp(-time / 0.0047))
    gain = min(16000 / max(map(abs, samples)), 76000 / math.sqrt(sum(x*x for x in samples)))
    return [round(x * gain) for x in samples]


if __name__ == "__main__":
    pcm = render()
    with wave.open(str(OUT), "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", ""))
        wav.writeframes(struct.pack(f"<{len(pcm)}h", *pcm))
