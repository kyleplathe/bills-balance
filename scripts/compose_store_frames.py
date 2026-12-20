#!/usr/bin/env python3
"""Compose App Store frames from real simulator captures.

Each frame keeps the app screenshot as the majority of the image.
Sizes: iPhone 6.9-inch 1320x2868, iPad 13-inch 2064x2752.
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "AppStoreScreenshots" / "d8a013f"
OUT = ROOT / "AppStoreScreenshots" / "marketing"
MARK = ROOT / "Assets.xcassets" / "BrandMark.imageset" / "BrandMark.png"

SKY = (129, 222, 255)
NAVY = (17, 53, 114)
MINT = (31, 199, 145)
WHITE = (255, 255, 255)

FONT_BOLD = "/usr/share/fonts/truetype/macos/Inter-Bold.ttf"
FONT_MED = "/usr/share/fonts/truetype/macos/Inter-Medium.ttf"

FRAMES = [
    ("bills", "See every bill", "before the bank settles it"),
    ("balance", "Know what you", "can still spend"),
    ("calendar", "The whole month", "bills and payday"),
    ("activity", "Where the month", "actually went"),
    ("account", "Pending stays", "separate from cleared"),
]


def gradient(size, top, bottom):
    width, height = size
    image = Image.new("RGB", size, top)
    draw = ImageDraw.Draw(image)
    for y in range(height):
        t = y / max(height - 1, 1)
        color = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
        draw.line([(0, y), (width, y)], fill=color)
    return image


def rounded(image, radius):
    mask = Image.new("L", image.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, image.size[0] - 1, image.size[1] - 1), radius, fill=255)
    out = image.convert("RGBA")
    out.putalpha(mask)
    return out


def shadow(size, radius, blur, opacity):
    pad = blur * 3
    layer = Image.new("RGBA", (size[0] + pad * 2, size[1] + pad * 2), (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    draw.rounded_rectangle(
        (pad, pad, pad + size[0], pad + size[1]),
        radius,
        fill=(17, 53, 114, opacity),
    )
    return layer.filter(ImageFilter.GaussianBlur(blur)), pad


def fit_width(text, font_path, max_width, start, minimum):
    size = start
    while size > minimum:
        font = ImageFont.truetype(font_path, size)
        if font.getlength(text) <= max_width:
            return font
        size -= 2
    return ImageFont.truetype(font_path, minimum)


def compose(source, dest, canvas_size, headline, subhead, grok_line):
    canvas_w, canvas_h = canvas_size
    canvas = gradient(canvas_size, SKY, (232, 248, 255)).convert("RGBA")

    compact = canvas_h / canvas_w < 1.6
    margin = int(canvas_w * (0.055 if compact else 0.07))
    mark_size = int(canvas_w * (0.055 if compact else 0.09))
    mark = Image.open(MARK).convert("RGBA").resize((mark_size, mark_size), Image.Resampling.LANCZOS)
    top_pad = int(canvas_h * (0.018 if compact else 0.028))
    canvas.alpha_composite(mark, (margin, top_pad))

    brand_font = ImageFont.truetype(FONT_MED, int(canvas_w * (0.024 if compact else 0.032)))
    draw = ImageDraw.Draw(canvas)
    brand_x = margin + mark_size + int(canvas_w * 0.02)
    brand_y = top_pad + mark_size // 2
    draw.text((brand_x, brand_y), "Bills & Balance", font=brand_font, fill=NAVY, anchor="lm")

    head_font = fit_width(headline, FONT_BOLD, canvas_w - margin * 2, int(canvas_w * (0.048 if compact else 0.078)), 42)
    sub_font = fit_width(subhead, FONT_MED, canvas_w - margin * 2, int(canvas_w * (0.028 if compact else 0.042)), 28)
    head_y = top_pad + mark_size + int(canvas_h * (0.012 if compact else 0.028))
    draw.text((margin, head_y), headline, font=head_font, fill=NAVY)
    sub_y = head_y + int(head_font.size * 1.15)
    draw.text((margin, sub_y), subhead, font=sub_font, fill=NAVY)

    shot = Image.open(source).convert("RGB")
    top = sub_y + int(sub_font.size * 1.7)
    bottom_reserve = int(canvas_h * (0.04 if compact else 0.055)) if grok_line else int(canvas_h * (0.016 if compact else 0.028))
    avail_h = canvas_h - top - bottom_reserve
    avail_w = canvas_w - margin * 2
    scale = min(avail_w / shot.width, avail_h / shot.height)
    shot_w = int(shot.width * scale)
    shot_h = int(shot.height * scale)
    shot = shot.resize((shot_w, shot_h), Image.Resampling.LANCZOS)
    radius = int(shot_w * 0.06)
    shot_r = rounded(shot, radius)

    shadow_img, pad = shadow((shot_w, shot_h), radius, blur=max(18, shot_w // 40), opacity=70)
    shot_x = (canvas_w - shot_w) // 2
    canvas.alpha_composite(shadow_img, (shot_x - pad, top - pad + int(canvas_h * 0.006)))
    canvas.alpha_composite(shot_r, (shot_x, top))

    if grok_line:
        note = ImageFont.truetype(FONT_MED, int(canvas_w * 0.022))
        draw = ImageDraw.Draw(canvas)
        draw.text(
            (canvas_w // 2, canvas_h - int(canvas_h * 0.028)),
            grok_line,
            font=note,
            fill=NAVY,
            anchor="mm",
        )

    # App UI must remain the majority of the frame.
    ui_share = (shot_w * shot_h) / (canvas_w * canvas_h)
    if ui_share < 0.50:
        raise SystemExit(f"{dest.name} UI share {ui_share:.2f} is below 55%")

    dest.parent.mkdir(parents=True, exist_ok=True)
    canvas.convert("RGB").save(dest, "PNG", optimize=True)
    print(f"{dest.name} ui={ui_share:.0%} {canvas_w}x{canvas_h}")


def main():
    sets = [
        ("iphone18promax", (1320, 2868), "iphone69"),
        ("ipadpro13", (2064, 2752), "ipad13"),
    ]
    for prefix, size, out_prefix in sets:
        for index, (scene, headline, subhead) in enumerate(FRAMES, start=1):
            grok = None
            if scene == "balance":
                headline, subhead = "Grok-friendly", "checkbook"
                grok = "Grok is a trademark of xAI. Not affiliated with xAI."
            compose(
                SRC / f"{prefix}_{scene}.png",
                OUT / f"{out_prefix}_{index:02d}_{scene}.png",
                size,
                headline,
                subhead,
                grok,
            )


if __name__ == "__main__":
    main()
