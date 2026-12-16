"""Render a dry relay contact click and its brief contact bounce for the Nixie HUD."""
import math
import random
import struct
import wave
from pathlib import Path

RATE = 44100
OUT = Path(__file__).resolve().parents[1] / "macos/Tokenory/Resources/Assets.xcassets/HUDNixieRelay.dataset/relay.wav"


def render():
    rng = random.Random(5092)
    frames = [0.0] * round(RATE * 0.052)
    for offset, level, decay in [(0, 0.36, 0.002), (0.004, 1, 0.004), (0.0053, 0.46, 0.002), (0.012, 0.24, 0.004)]:
        start = round(offset * RATE)
        low = body = 0.0
        for i in range(start, len(frames)):
            t = (i - start) / RATE
            noise = rng.uniform(-1, 1)
            low += 0.57 * (noise - low)
            body += 0.19 * (low - body)
            frames[i] += (low - body + 0.7 * body) * level * min(1, t / 0.00018) * math.exp(-t / decay)
    scale = min(19000 / max(map(abs, frames)), 90000 / math.sqrt(sum(x*x for x in frames)))
    return [round(x * scale) for x in frames]


if __name__ == "__main__":
    pcm = render()
    with wave.open(str(OUT), "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", ""))
        wav.writeframes(struct.pack(f"<{len(pcm)}h", *pcm))
