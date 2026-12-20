#!/usr/bin/env python3
"""Place real app screenshots into Higgsfield device plates.

Plates live in AppStoreScreenshots/device-plates/.
Raw captures live in AppStoreScreenshots/d8a013f/.
Output is AppStoreScreenshots/marketing-device/.
"""

from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "AppStoreScreenshots" / "d8a013f"
PLATES = ROOT / "AppStoreScreenshots" / "device-plates"
OUT = ROOT / "AppStoreScreenshots" / "marketing-device"

IPHONE = [
    ("iphone18promax_bills.png", "iphone69_01_bills.png"),
    ("iphone18promax_balance.png", "iphone69_02_balance.png"),
    ("iphone18promax_calendar.png", "iphone69_03_calendar.png"),
    ("iphone18promax_activity.png", "iphone69_04_activity.png"),
    ("iphone18promax_account.png", "iphone69_05_account.png"),
]
IPAD = [
    ("ipadpro13_bills.png", "ipad13_01_bills.png"),
    ("ipadpro13_balance.png", "ipad13_02_balance.png"),
    ("ipadpro13_calendar.png", "ipad13_03_calendar.png"),
    ("ipadpro13_activity.png", "ipad13_04_activity.png"),
    ("ipadpro13_account.png", "ipad13_05_account.png"),
]


def green_mask(image):
    pixels = np.asarray(image.convert("RGB"))
    return (pixels[:, :, 1] > 160) & (pixels[:, :, 0] < 100) & (pixels[:, :, 2] < 100)


def glass_box(mask, top_extra):
    rows, cols = np.where(mask)
    return int(cols.min()), max(0, int(rows.min()) - top_extra), int(cols.max()), int(rows.max())


def paste_ui(plate, shot, box):
    x0, y0, x1, y1 = box
    width, height = x1 - x0 + 1, y1 - y0 + 1
    ui = shot.convert("RGB").resize((width, height), Image.Resampling.LANCZOS)
    green = green_mask(plate)
    glass = Image.new("L", plate.size, 0)
    radius = int(min(width, height) * 0.09)
    ImageDraw.Draw(glass).rounded_rectangle((x0, y0, x1, y1), radius, fill=255)
    union = np.maximum(green.astype(np.uint8) * 255, np.asarray(glass))
    mask = Image.fromarray(union, "L").filter(ImageFilter.MaxFilter(3))
    layer = Image.new("RGB", plate.size)
    layer.paste(ui, (x0, y0))
    out = plate.copy()
    out.paste(layer, (0, 0), mask)
    return out


def fit_iphone(image):
    canvas = Image.new("RGB", (1320, 2868), (12, 21, 41))
    scaled_h = round(image.height * (1320 / image.width))
    scaled = image.resize((1320, scaled_h), Image.Resampling.LANCZOS)
    pad = 2868 - scaled_h
    top_h = pad // 2
    top = scaled.crop((0, 0, 1320, 24)).resize((1320, top_h), Image.Resampling.BICUBIC)
    bottom = scaled.crop((0, scaled_h - 24, 1320, scaled_h)).resize((1320, pad - top_h), Image.Resampling.BICUBIC)
    canvas.paste(top, (0, 0))
    canvas.paste(scaled, (0, top_h))
    canvas.paste(bottom, (0, top_h + scaled_h))
    return canvas


def main():
    iphone = Image.open(PLATES / "iphone-plate.png").convert("RGB")
    ipad = Image.open(PLATES / "ipad-plate.png").convert("RGB")
    ibox = glass_box(green_mask(iphone), 28)
    pbox = glass_box(green_mask(ipad), 8)
    OUT.mkdir(parents=True, exist_ok=True)
    for src, dest in IPHONE:
        frame = fit_iphone(paste_ui(iphone, Image.open(SRC / src), ibox))
        frame.save(OUT / dest, "PNG", optimize=True)
        print(dest, frame.size)
    for src, dest in IPAD:
        frame = paste_ui(ipad, Image.open(SRC / src), pbox).resize((2064, 2752), Image.Resampling.LANCZOS)
        frame.save(OUT / dest, "PNG", optimize=True)
        print(dest, frame.size)


if __name__ == "__main__":
    main()
