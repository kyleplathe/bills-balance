#!/usr/bin/env python3
"""Render App Store and social mockups from raw simulator screenshots.

The device frame is drawn in code. The screenshot is only resized with LANCZOS
and clipped to the screen. Output PNGs are flattened RGB with no alpha.
"""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_INPUT = ROOT / "AppStoreScreenshots" / "d8a013f"
DEFAULT_OUT = ROOT / "AppStoreScreenshots" / "mockups"
DEFAULT_MANIFEST = ROOT / "scripts" / "mockup_manifest.json"
BRAND_MARK = ROOT / "Assets.xcassets" / "BrandMark.imageset" / "BrandMark.png"

SKY = (129, 222, 255)
NAVY = (17, 53, 114)
MINT = (31, 199, 145)
ACCENT = (53, 100, 241)
DARK_LAUNCH = (8, 28, 64)
LIGHT_BOTTOM = (232, 248, 255)
GRID_NAVY = (12, 20, 41)
WHITE = (255, 255, 255)

SIZES = {
    "iphone69": (1320, 2868),
    "iphone69-1290": (1290, 2796),
    "iphone65": (1284, 2778),
    "ipad13": (2064, 2752),
    "ipad13-landscape": (2752, 2064),
    "social45": (1080, 1350),
    "social916": (1080, 1920),
}

SF_CANDIDATES = [
    Path("/System/Library/Fonts/SFNS.ttf"),
    Path("/Library/Fonts/SF-Pro.ttf"),
    Path("/Library/Fonts/SF-Pro-Display-Bold.otf"),
]
INTER_BOLD = [
    Path("/usr/share/fonts/truetype/macos/Inter-Bold.ttf"),
    Path("/Library/Fonts/Inter-Bold.ttf"),
    Path.home() / "Library/Fonts/Inter-Bold.ttf",
]
INTER_MEDIUM = [
    Path("/usr/share/fonts/truetype/macos/Inter-Medium.ttf"),
    Path("/Library/Fonts/Inter-Medium.ttf"),
    Path.home() / "Library/Fonts/Inter-Medium.ttf",
]

SCALE = 3


class MockupError(SystemExit):
    pass


def first_existing(paths):
    for path in paths:
        if path and Path(path).is_file():
            return Path(path)
    return None


def resolve_fonts(bold_override, medium_override):
    if bold_override or medium_override:
        bold = Path(bold_override) if bold_override else None
        medium = Path(medium_override) if medium_override else None
        missing = [str(path) for path in (bold, medium) if path is None or not path.is_file()]
        if missing:
            raise MockupError("Missing font file: " + ", ".join(missing))
        return bold, medium

    sf = first_existing(SF_CANDIDATES)
    if sf is not None:
        return sf, sf

    bold = first_existing(INTER_BOLD)
    medium = first_existing(INTER_MEDIUM)
    missing = []
    if bold is None:
        missing.append("Inter Bold (Inter-Bold.ttf)")
    if medium is None:
        missing.append("Inter Medium (Inter-Medium.ttf)")
    if missing:
        searched = [
            *(str(path) for path in SF_CANDIDATES),
            *(str(path) for path in INTER_BOLD),
            *(str(path) for path in INTER_MEDIUM),
        ]
        raise MockupError(
            "No usable font found. Missing "
            + " and ".join(missing)
            + ". SF Pro was not installed. Searched: "
            + ", ".join(searched)
            + ". Pass --font-bold and --font-medium."
        )
    return bold, medium


def load_manifest(path):
    if path is None or not Path(path).is_file():
        return {}
    path = Path(path)
    if path.suffix.lower() == ".csv":
        rows = {}
        with path.open(newline="") as handle:
            for row in csv.DictReader(handle):
                name = row.get("filename") or row.get("file")
                if name:
                    rows[name] = row
        return rows
    with path.open() as handle:
        data = json.load(handle)
    if not isinstance(data, dict):
        raise MockupError(f"Manifest {path} must be a JSON object keyed by filename.")
    return data


def detect_device(image):
    width, height = image.size
    long_side = max(width, height)
    short_side = min(width, height)
    ratio = long_side / short_side
    # iPad screens are closer to 4:3. iPhones are taller than 1.9.
    if ratio < 1.7:
        return "ipad"
    return "iphone"


def detect_size(image, device):
    width, height = image.size
    landscape = width > height
    if device == "ipad":
        return "ipad13-landscape" if landscape else "ipad13"
    if (width, height) == (1284, 2778) or (width, height) == (2778, 1284):
        return "iphone65"
    if (width, height) == (1290, 2796) or (width, height) == (2796, 1290):
        return "iphone69-1290"
    return "iphone69"


def parse_color(value):
    text = value.strip().lstrip("#")
    if len(text) != 6:
        raise MockupError(f"Color must be #RRGGBB, got {value}")
    return tuple(int(text[i : i + 2], 16) for i in (0, 2, 4))


def vertical_gradient(size, top, bottom):
    width, height = size
    image = Image.new("RGB", size, top)
    draw = ImageDraw.Draw(image)
    for y in range(height):
        t = y / max(height - 1, 1)
        color = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
        draw.line([(0, y), (width, y)], fill=color)
    return image


def make_background(size, theme, plain_color):
    width, height = size
    if theme == "plain":
        return Image.new("RGB", size, plain_color)
    if theme == "light":
        return vertical_gradient(size, SKY, LIGHT_BOTTOM)

    canvas = vertical_gradient(size, DARK_LAUNCH, GRID_NAVY).convert("RGBA")
    glow = Image.new("RGBA", size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(glow)
    cx, cy = width // 2, int(height * 0.52)
    radius = int(min(width, height) * 0.42)
    draw.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=(*SKY, 38))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=max(24, width // 18)))
    canvas = Image.alpha_composite(canvas, glow)

    grid = Image.new("RGBA", size, (0, 0, 0, 0))
    grid_draw = ImageDraw.Draw(grid)
    spacing = max(12, round(28 * width / 1080))
    line = (*SKY, 28)
    for x in range(0, width, spacing):
        grid_draw.line([(x, 0), (x, height)], fill=line, width=max(1, width // 900))
    for y in range(0, height, spacing):
        grid_draw.line([(0, y), (width, y)], fill=line, width=max(1, width // 900))
    canvas = Image.alpha_composite(canvas, grid)
    return canvas.convert("RGB")


def fit_font(path, text, max_width, start, minimum):
    size = start
    while size > minimum:
        font = ImageFont.truetype(str(path), size)
        if font.getlength(text) <= max_width:
            return font
        size -= 2
    font = ImageFont.truetype(str(path), minimum)
    if text and font.getlength(text) > max_width:
        raise MockupError(f"Text does not fit: {text}")
    return font


def rounded_mask(size, radius):
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius, fill=255)
    return mask


def draw_device(screenshot, device):
    """Return an RGBA device frame with an empty screen, plus the screen rectangle."""
    shot = screenshot.convert("RGB")
    screen_w, screen_h = shot.size
    landscape = screen_w > screen_h

    if device == "iphone":
        inset = 0.058 * screen_w
        rim = 0.009 * screen_w
        outer_radius = 0.145 * screen_w
    else:
        inset = 0.032 * screen_w
        rim = 0.006 * screen_w
        outer_radius = 0.045 * screen_w

    # Buttons sit outside the body, so pad the canvas.
    button_pad = max(8, int(screen_w * 0.018))
    body_w = screen_w + 2 * inset
    body_h = screen_h + 2 * inset
    canvas_w = int(round(body_w + 2 * button_pad))
    canvas_h = int(round(body_h + 2 * button_pad))

    hi_w, hi_h = canvas_w * SCALE, canvas_h * SCALE
    hi = Image.new("RGBA", (hi_w, hi_h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(hi)

    def s(value):
        return int(round(value * SCALE))

    body = (
        s(button_pad),
        s(button_pad),
        s(button_pad + body_w) - 1,
        s(button_pad + body_h) - 1,
    )
    radius = s(outer_radius)
    rim_px = max(SCALE, s(rim))

    # Side buttons, drawn first so the body covers their inner edge.
    button_fill = (168, 174, 184, 255)
    button_edge = (214, 218, 224, 255)
    thickness = max(SCALE * 2, s(screen_w * 0.012))
    if device == "iphone" and not landscape:
        specs = [
            ("left", 0.18, 0.045),
            ("left", 0.26, 0.075),
            ("left", 0.35, 0.075),
            ("right", 0.28, 0.11),
        ]
    elif device == "iphone":
        specs = [
            ("top", 0.18, 0.045),
            ("top", 0.26, 0.075),
            ("top", 0.35, 0.075),
            ("bottom", 0.28, 0.11),
        ]
    elif not landscape:
        specs = [("top", 0.78, 0.08), ("right", 0.16, 0.07), ("right", 0.25, 0.07)]
    else:
        specs = [("left", 0.78, 0.08), ("bottom", 0.16, 0.07), ("bottom", 0.25, 0.07)]

    for edge, start, length in specs:
        if edge in ("left", "right"):
            y0 = s(button_pad + body_h * start)
            y1 = s(button_pad + body_h * (start + length))
            if edge == "left":
                x0, x1 = s(button_pad - thickness * 0.72), s(button_pad + rim)
            else:
                x0, x1 = s(button_pad + body_w - rim), s(button_pad + body_w + thickness * 0.72)
            draw.rounded_rectangle((x0, y0, x1, y1), thickness // 2, fill=button_fill)
            draw.line([(x0 + 1, y0 + 2), (x0 + 1, y1 - 2)], fill=button_edge, width=max(1, SCALE // 2))
        else:
            x0 = s(button_pad + body_w * start)
            x1 = s(button_pad + body_w * (start + length))
            if edge == "top":
                y0, y1 = s(button_pad - thickness * 0.72), s(button_pad + rim)
            else:
                y0, y1 = s(button_pad + body_h - rim), s(button_pad + body_h + thickness * 0.72)
            draw.rounded_rectangle((x0, y0, x1, y1), thickness // 2, fill=button_fill)

    # Brushed titanium rim: vertical metal gradient clipped to the body.
    metal = Image.new("RGBA", (hi_w, hi_h), (0, 0, 0, 0))
    metal_px = metal.load()
    top_y, bot_y = body[1], body[3]
    for y in range(top_y, bot_y + 1):
        t = (y - top_y) / max(bot_y - top_y, 1)
        # Bright band near the top, softer lift near the bottom.
        highlight = max(0.0, 1.0 - abs(t - 0.08) / 0.16) * 70
        lower = max(0.0, 1.0 - abs(t - 0.92) / 0.12) * 28
        shade = 118 + highlight + lower - t * 18
        color = (
            int(min(232, shade + 8)),
            int(min(236, shade + 10)),
            int(min(242, shade + 16)),
            255,
        )
        for x in range(body[0], body[2] + 1):
            metal_px[x, y] = color
    body_mask = Image.new("L", (hi_w, hi_h), 0)
    ImageDraw.Draw(body_mask).rounded_rectangle(body, radius, fill=255)
    hi.paste(metal, (0, 0), body_mask)

    # Dark body inside the rim.
    inner = (
        body[0] + rim_px,
        body[1] + rim_px,
        body[2] - rim_px,
        body[3] - rim_px,
    )
    inner_radius = max(1, radius - rim_px)
    draw = ImageDraw.Draw(hi)
    draw.rounded_rectangle(inner, inner_radius, fill=(18, 20, 24, 255))

    screen_x = s(button_pad + inset)
    screen_y = s(button_pad + inset)
    screen_box_hi = (screen_x, screen_y, screen_x + s(screen_w) - 1, screen_y + s(screen_h) - 1)
    screen_radius = max(1, radius - s(inset))

    # Leave the screen empty. The capture is pasted once, after the frame is scaled.
    draw.rounded_rectangle(screen_box_hi, screen_radius, fill=(0, 0, 0, 255))
    draw.rounded_rectangle(screen_box_hi, screen_radius, outline=(8, 8, 10, 180), width=max(1, SCALE // 2))

    device_img = hi.resize((canvas_w, canvas_h), Image.Resampling.LANCZOS)
    screen_rect = (
        int(round(button_pad + inset)),
        int(round(button_pad + inset)),
        int(round(screen_w)),
        int(round(screen_h)),
    )
    return device_img, screen_rect


def add_shadow(canvas, device_img, xy):
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    alpha = device_img.getchannel("A")
    blob = Image.new("RGBA", device_img.size, (0, 0, 0, 0))
    blob.putalpha(alpha.point(lambda value: int(value * 0.55)))
    offset = (xy[0], xy[1] + max(8, canvas.size[1] // 180))
    shadow.paste(blob, offset, blob)
    blur = max(10, canvas.size[0] // 70)
    shadow = shadow.filter(ImageFilter.GaussianBlur(blur))
    base = canvas.convert("RGBA")
    base = Image.alpha_composite(base, shadow)
    base.alpha_composite(device_img, xy)
    return base.convert("RGB")


def draw_wordmark(draw, xy, font, theme):
    x, y = xy
    primary = WHITE if theme == "dark" else NAVY
    draw.text((x, y), "Bills", font=font, fill=primary, anchor="lm")
    x += font.getlength("Bills") + font.size * 0.28
    draw.text((x, y), "&", font=font, fill=MINT, anchor="lm")
    x += font.getlength("&") + font.size * 0.28
    draw.text((x, y), "Balance", font=font, fill=primary, anchor="lm")


def render(screenshot, device, size_name, theme, mode, headline, subheadline, footer, fonts, plain_color):
    canvas_size = SIZES[size_name]
    # Landscape iPad output requires a landscape screenshot, and vice versa.
    shot_landscape = screenshot.size[0] > screenshot.size[1]
    size_landscape = canvas_size[0] > canvas_size[1]
    if device == "ipad" and shot_landscape != size_landscape and size_name.startswith("ipad"):
        raise MockupError(
            f"{size_name} expects a {'landscape' if size_landscape else 'portrait'} screenshot, "
            f"got {screenshot.size[0]}x{screenshot.size[1]}"
        )

    canvas = make_background(canvas_size, theme, plain_color)
    bold, medium = fonts
    width, height = canvas_size
    margin = int(width * 0.07)
    text_bottom = int(height * 0.04) if mode == "device" else int(height * 0.035)

    if mode == "headline":
        draw = ImageDraw.Draw(canvas)
        mark_size = int(width * (0.055 if height / width < 1.6 else 0.078))
        mark = Image.open(BRAND_MARK).convert("RGBA").resize((mark_size, mark_size), Image.Resampling.LANCZOS)
        top = int(height * 0.028)
        canvas.paste(mark, (margin, top), mark)
        word_font = ImageFont.truetype(str(medium), max(18, int(width * 0.028)))
        draw_wordmark(draw, (margin + mark_size + int(width * 0.018), top + mark_size // 2), word_font, theme)

        head_color = WHITE if theme == "dark" else NAVY
        sub_color = MINT if theme == "dark" else NAVY
        head_font = fit_font(bold, headline or "", width - margin * 2, int(width * 0.062), 28)
        head_y = top + mark_size + int(height * 0.018)
        if headline:
            draw.text((margin, head_y), headline, font=head_font, fill=head_color)
            head_y += int(head_font.size * 1.12)
        if subheadline:
            sub_font = fit_font(medium, subheadline, width - margin * 2, int(width * 0.036), 20)
            draw.text((margin, head_y), subheadline, font=sub_font, fill=sub_color)
            head_y += int(sub_font.size * 1.25)
        text_bottom = head_y + int(height * 0.012)
        if footer:
            foot_font = fit_font(medium, footer, width - margin * 2, max(16, int(width * 0.018)), 12)
        else:
            foot_font = None
    else:
        foot_font = None
        footer = None

    footer_reserve = int(height * 0.045) if footer else int(height * 0.03)
    avail_w = width - margin * 2
    avail_h = height - text_bottom - footer_reserve

    # Fit the device, including buttons and shadow room, into the remaining area.
    probe, screen_rect = draw_device(screenshot, device)
    scale = min(avail_w / probe.size[0], avail_h / probe.size[1])
    new_size = (max(1, int(probe.size[0] * scale)), max(1, int(probe.size[1] * scale)))
    device_img = probe.resize(new_size, Image.Resampling.LANCZOS)
    screen_x = int(round(screen_rect[0] * scale))
    screen_y = int(round(screen_rect[1] * scale))
    screen_w = int(round(screen_rect[2] * scale))
    screen_h = int(round(screen_rect[3] * scale))
    if device == "iphone":
        screen_radius = max(1, int(round(screen_w * (0.145 - 0.058))))
    else:
        screen_radius = max(1, int(round(screen_w * (0.045 - 0.032))))
    ui = screenshot.convert("RGB").resize((screen_w, screen_h), Image.Resampling.LANCZOS)
    device_img.paste(ui, (screen_x, screen_y), rounded_mask((screen_w, screen_h), screen_radius))

    x = (width - device_img.size[0]) // 2
    y = text_bottom + max(0, (avail_h - device_img.size[1]) // 2)
    canvas = add_shadow(canvas, device_img, (x, y))

    if footer and foot_font is not None:
        draw = ImageDraw.Draw(canvas)
        draw.text(
            (width // 2, height - int(height * 0.022)),
            footer,
            font=foot_font,
            fill=WHITE if theme == "dark" else NAVY,
            anchor="mm",
        )

    ui_share = (screen_w * screen_h) / (width * height)
    if mode == "headline" and size_name.startswith(("iphone", "ipad")) and ui_share < 0.50:
        raise MockupError(
            f"App UI share {ui_share:.1%} is below 50% for {size_name} headline layout."
        )
    return canvas.convert("RGB"), ui_share


def verify_screen(output, screenshot, device_origin_unused=None):
    """Confirm the exported frame still contains the screenshot's interior colors."""
    shot = np.asarray(screenshot.convert("RGB"))
    # Sample a few interior pixels from the source. They must appear in the output
    # after the LANCZOS resize, allowing a small resampling difference.
    h, w = shot.shape[:2]
    samples = [
        shot[h // 2, w // 2],
        shot[h // 3, w // 3],
        shot[(2 * h) // 3, (2 * w) // 3],
    ]
    frame = np.asarray(output)
    for sample in samples:
        delta = np.abs(frame.astype(np.int16) - sample.astype(np.int16)).sum(axis=2)
        if delta.min() > 48:
            raise MockupError("Rendered frame does not contain the source screenshot colors.")


def iter_inputs(path):
    path = Path(path)
    if path.is_file():
        return [path]
    if not path.is_dir():
        raise MockupError(f"Input not found: {path}")
    files = sorted(item for item in path.iterdir() if item.suffix.lower() == ".png")
    if not files:
        raise MockupError(f"No PNG screenshots in {path}")
    return files


def output_name(source, size_name, mode):
    return f"{source.stem}_{size_name}_{mode}.png"


def main(argv=None):
    parser = argparse.ArgumentParser(description="Render Bills & Balance device mockups.")
    parser.add_argument("--input", default=str(DEFAULT_INPUT), help="Screenshot PNG or folder of PNGs.")
    parser.add_argument("--out", default=str(DEFAULT_OUT), help="Output folder.")
    parser.add_argument("--theme", choices=("dark", "light", "plain"), default="dark")
    parser.add_argument("--color", default="#081C40", help="Solid color for --theme plain.")
    parser.add_argument("--mode", choices=("headline", "device"), default="headline")
    parser.add_argument("--manifest", default=str(DEFAULT_MANIFEST))
    parser.add_argument("--device", choices=("iphone", "ipad"))
    parser.add_argument("--size", choices=tuple(SIZES))
    parser.add_argument("--font-bold")
    parser.add_argument("--font-medium")
    args = parser.parse_args(argv)

    fonts = resolve_fonts(args.font_bold, args.font_medium)
    manifest = load_manifest(args.manifest) if args.mode == "headline" else {}
    plain = parse_color(args.color)
    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    for source in iter_inputs(args.input):
        screenshot = Image.open(source)
        device = args.device or detect_device(screenshot)
        size_name = args.size or detect_size(screenshot, device)
        entry = manifest.get(source.name, {})
        mode = entry.get("mode", args.mode) if args.mode == "headline" else args.mode
        if args.mode == "device":
            mode = "device"
        headline = entry.get("headline", "")
        subheadline = entry.get("subheadline", "")
        footer = entry.get("footer")
        if mode == "headline" and not headline:
            raise MockupError(f"No headline for {source.name}. Add it to the manifest or use --mode device.")

        frame, ui_share = render(
            screenshot,
            device,
            size_name,
            args.theme,
            mode,
            headline,
            subheadline,
            footer,
            fonts,
            plain,
        )
        expected = SIZES[size_name]
        if frame.size != expected:
            raise MockupError(f"{source.name} rendered {frame.size}, expected {expected}")
        if frame.mode != "RGB":
            raise MockupError(f"{source.name} was not flattened to RGB")
        verify_screen(frame, screenshot)
        dest = out_dir / output_name(source, size_name, mode)
        frame.save(dest, "PNG", optimize=True)
        print(f"{dest} {frame.size[0]}x{frame.size[1]} ui={ui_share:.1%} device={device}")


if __name__ == "__main__":
    try:
        main()
    except MockupError as error:
        print(error, file=sys.stderr)
        raise
