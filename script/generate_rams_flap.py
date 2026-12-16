"""Render the short, dry plastic impact of a spring-loaded split flap."""

import math
import random
import struct
import wave
from pathlib import Path

RATE = 44100
OUT = (Path(__file__).resolve().parents[1] / "macos/Tokenory/Resources"
       / "Assets.xcassets/HUDRamsFlap.dataset/flap.wav")


def render():
    rng = random.Random(7721)
    frames = [0.0] * round(RATE * 0.078)

    def impact(start, power, decay, bands):
        # Filter a brief noise burst through broad, damped panel resonances.
        for center, bandwidth, weight in bands:
            radius = math.exp(-math.pi * bandwidth / RATE)
            feedback = 2 * radius * math.cos(math.tau * center / RATE)
            gain = weight * math.sqrt(1 - radius**2) * math.sin(math.tau * center / RATE)
            prev = older = 0.0
            offset = round(RATE * start)
            for i in range(offset, len(frames)):
                t = (i - offset) / RATE
                force = gain * rng.uniform(-1, 1) * math.exp(-t / decay)
                prev, older = force + feedback * prev - radius**2 * older, prev
                frames[i] += power * prev * min(1, t / 0.00035)

    plastic = [(470, 145, 0.8), (985, 280, 1.0), (1820, 450, 0.7), (3240, 1020, 0.45)]
    edge = [(1870, 840, 0.65), (4090, 1680, 0.9), (6300, 3000, 0.45)]
    impact(0, 0.38, 0.003, edge)          # hinge
    impact(0.002, 0.14, 0.010, edge)      # thin leaf brushing past
    impact(0.009, 1, 0.006, plastic)       # landing
    impact(0.0094, 0.63, 0.002, edge)
    impact(0.023, 0.35, 0.004, plastic)    # rebound against the stop
    impact(0.031, 0.14, 0.008, plastic)

    # Match the energy of one mechanical click while leaving transient headroom.
    scale = min(21000 / max(map(abs, frames)), 117000 / math.sqrt(sum(x*x for x in frames)))
    return [round(x * scale) for x in frames]


if __name__ == "__main__":
    pcm = render()
    with wave.open(str(OUT), "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", ""))
        wav.writeframes(struct.pack(f"<{len(pcm)}h", *pcm))
