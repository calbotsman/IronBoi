"""Render MYO's social profile image, banners and carousel paper.

Follows Zara's direction (2026-12-02): the icon blob at ~72% of the circle,
halo halved, on cream; banners (label darkened and enlarged after her review) are paper + a mono COACH label + one real
coach line, no blob and no wordmark. The blob is drawn by the same math as
the app icon (docs/design/logo/render_merge.py).

    python make_assets.py            # needs numpy + pillow
    python make_assets.py "Got kettlebells. Anything else?"   # another banner line

Fonts: Inter and IBM Plex Mono (both open licence) stand in for the app's
system sans and mono, because Apple's San Francisco is licensed for app
mock-ups only. Point SANS / MONO at other files to change them.
"""
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "..", "design", "logo"))
from render_merge import render  # noqa: E402

CREAM = (0xFC, 0xF4, 0xE8)
INK = (0x1A, 0x14, 0x10)
FONT_DIRS = [os.path.expanduser("~/Library/Fonts"), "/Library/Fonts", HERE]
SANS = ["Inter_28pt-Medium.ttf", "Inter_24pt-Medium.ttf", "Inter-Medium.ttf", "Inter_28pt-Regular.ttf"]
MONO = ["IBMPlexMono-Medium.ttf", "IBMPlexMono-Regular.ttf"]
LINE = sys.argv[1] if len(sys.argv) > 1 else "Hi, I\u2019m your coach."


def font(names, size):
    for d in FONT_DIRS:
        for n in names:
            p = os.path.join(d, n)
            if os.path.exists(p):
                return ImageFont.truetype(p, size)
    raise SystemExit(f"Install one of {names} or edit SANS / MONO in this file.")


def paper(w, h, grain=0.035):
    """Cream with the same film grain the blob carries."""
    rng = np.random.default_rng(7)
    g = (rng.random((h, w, 1)) - 0.5) * grain
    base = np.array(CREAM)[None, None, :] / 255
    return Image.fromarray((np.clip(base + g, 0, 1) * 255).astype(np.uint8))


def banner(w, h, cy, label_px, line_px):
    """Label + line centred on (w/2, cy)."""
    img = paper(w, h)
    d = ImageDraw.Draw(img)
    mono, sans = font(MONO, label_px), font(SANS, line_px)
    label = "C O A C H"
    gap = int(line_px * 0.45)
    lw = d.textlength(label, font=mono)
    tw = d.textlength(LINE, font=sans)
    top = cy - (label_px + gap + line_px) // 2
    # label: the app's secondary ink (70%) on cream, about 6.5:1
    grey = tuple(int(CREAM[i] * 0.3 + INK[i] * 0.7) for i in range(3))
    d.text(((w - lw) / 2, top), label, font=mono, fill=grey)
    d.text(((w - tw) / 2, top + label_px + gap), LINE, font=sans, fill=INK)
    return img


if __name__ == "__main__":
    # Profile: the icon's "sinking" scene scaled 1.2x about its own centre
    # (silhouette ~72% of the frame), halo halved.
    render(1080, body=(-0.102, 0.006, 0.624), drops=[(0.510, -0.414, 0.216)],
           fuse=0.264, glow=0.07).save(os.path.join(HERE, "profile-1080.png"))
    # X header 1500x500: the avatar covers the bottom-left, so sit a little high.
    banner(1500, 500, 215, 31, 64).save(os.path.join(HERE, "header-x-1500x500.png"))
    # YouTube banner 2560x1440: everything inside the centred 1546x423 safe area.
    banner(2560, 1440, 720, 48, 96).save(os.path.join(HERE, "banner-youtube-2560x1440.png"))
    # Carousel ground, reused on every slide.
    paper(1080, 1350).save(os.path.join(HERE, "carousel-paper-1080x1350.png"))
    print("wrote profile, two banners and carousel paper to", HERE)
