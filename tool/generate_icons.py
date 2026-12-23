#!/usr/bin/env python3
"""Resize the approved winter brand master for every platform; Pillow only.

Edit assets/branding/app-icon.svg, then export a transparent 1024px RGBA PNG to
assets/branding/app-icon-master.png before running this script. The checked-in
master keeps routine generation independent of an SVG renderer.
"""
from pathlib import Path
import json
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
MASTER = ROOT / 'assets/branding/app-icon-master.png'
MASTER_SIZE = (1024, 1024)


def load_master(path: Path) -> Image.Image:
    with Image.open(path) as image:
        if image.size != MASTER_SIZE:
            raise ValueError(f'Brand master must be 1024x1024, got {image.size}')
        canvas = image.convert('RGBA')
        if canvas.getchannel('A').getextrema() != (0, 255):
            raise ValueError('Brand master must contain transparent space and opaque artwork')
        return canvas


def save(canvas: Image.Image, relative: str, size: int):
    path = ROOT / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    canvas.resize((size, size), Image.Resampling.LANCZOS).save(path)


def save_windows_icon(canvas: Image.Image):
    # Windows has no launcher mask. Use a centred square viewport around the
    # same artwork, keeping a small transparent inset for antialiasing.
    left, top, right, bottom = canvas.getchannel('A').getbbox()
    side = round(max(right - left, bottom - top) / 0.92)
    x, y = (left + right - side) // 2, (top + bottom - side) // 2
    icon = ROOT / 'windows/runner/resources/app_icon.ico'
    icon.parent.mkdir(parents=True, exist_ok=True)
    art = canvas.crop((x, y, x + side, y + side))
    frames = []
    for size in (16, 20, 24, 28, 32, 36, 40, 48, 64, 128, 256):
        frame = art.resize((size, size), Image.Resampling.LANCZOS)
        # Remove the 1/255 resampling fringe on transparent taskbar pixels.
        frame.putalpha(frame.getchannel('A').point(lambda a: 0 if a <= 1 else a))
        frames.append(frame)
    frames[-1].save(icon, format='ICO', sizes=[f.size for f in frames], append_images=frames[:-1])


def main():
    canvas = load_master(MASTER)
    # Apple launcher and maskable PWA icons require a complete backing surface.
    # Ordinary Windows, web and in-app artwork keeps its native transparency.
    backed = Image.new('RGBA', MASTER_SIZE, '#253849')
    backed.alpha_composite(canvas)
    backed = backed.convert('RGB')
    for size in (192, 512):
        save(canvas, f'web/icons/Icon-{size}.png', size)
        save(backed, f'web/icons/Icon-maskable-{size}.png', size)
    save(canvas, 'web/favicon.png', 64)
    # Use the same approved artwork for in-app branding, not an action glyph.
    save(canvas, 'assets/branding/app-icon.png', 192)
    ios = ROOT / 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
    for spec in json.loads((ios / 'Contents.json').read_text(encoding='utf-8'))['images']:
        size = round(float(spec['size'].split('x')[0]) * float(spec['scale'].rstrip('x')))
        save(backed, str((ios / spec['filename']).relative_to(ROOT)), size)
    for density, size in {'mdpi':48, 'hdpi':72, 'xhdpi':96, 'xxhdpi':144, 'xxxhdpi':192}.items():
        save(canvas, f'android/app/src/main/res/mipmap-{density}/ic_launcher.png', size)
    save_windows_icon(canvas)
    print('Generated web, iOS, Android and Windows app icons from the approved winter master.')


if __name__ == '__main__':
    main()
