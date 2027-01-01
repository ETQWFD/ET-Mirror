#!/usr/bin/env python3
"""生成 ET Mirror 的应用图标、托盘图标与 Android 启动图标。"""
import os
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = 4  # 超采样倍数


def draw_cast(draw, size, color, screen=True):
    """在 size x size 画布上画白色投屏符号（左下角圆点 + 两道弧 + 右上屏幕）。"""
    u = size / 100.0
    if screen:
        x0, y0, x1, y1 = 36 * u, 20 * u, 84 * u, 60 * u
        w = max(1, int(4.2 * u))
        draw.rounded_rectangle([x0, y0, x1, y1], radius=int(10 * u), outline=color, width=w)
    cx, cy = 18 * u, 82 * u
    # 圆点
    r_dot = 5.5 * u
    draw.ellipse([cx - r_dot, cy - r_dot, cx + r_dot, cy + r_dot], fill=color)
    # 两道弧线（从正上方到正右方）
    for r_mul in (15.5, 28.0):
        r = r_mul * u
        w = max(1, int(5.0 * u))
        draw.arc([cx - r, cy - r, cx + r, cy + r], start=270, end=360, fill=color, width=w)


def app_icon(size=1024):
    img = Image.new("RGBA", (size * S, size * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    SZ = size * S
    # 渐变底色 #2F81F7 -> #1F6FEB
    grad = Image.new("RGBA", (SZ, SZ), (0, 0, 0, 0))
    gd = ImageDraw.Draw(grad)
    for y in range(SZ):
        t = y / max(1, SZ - 1)
        r = int(0x2F + (0x1F - 0x2F) * t)
        g = int(0x81 + (0x6F - 0x81) * t)
        b = int(0xF7 + (0xEB - 0xF7) * t)
        gd.line([(0, y), (SZ, y)], fill=(r, g, b, 255))
    mask = Image.new("L", (SZ, SZ), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, SZ - 1, SZ - 1], radius=int(SZ * 0.22), fill=255)
    img.paste(grad, (0, 0), mask)
    draw_cast(d, SZ, (255, 255, 255, 255), screen=True)
    return img.resize((size, size), Image.LANCZOS)


def tray_icon(size=64):
    img = Image.new("RGBA", (size * S, size * S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    SZ = size * S
    d.rounded_rectangle([0, 0, SZ - 1, SZ - 1], radius=int(SZ * 0.24), fill=(0x1F, 0x6F, 0xEB, 255))
    draw_cast(d, SZ, (255, 255, 255, 255), screen=False)
    return img.resize((size, size), Image.LANCZOS)


def main():
    assets = os.path.join(ROOT, "assets")
    os.makedirs(assets, exist_ok=True)
    icon = app_icon(1024)
    icon.save(os.path.join(assets, "icon.png"))
    icon.resize((512, 512), Image.LANCZOS).save(os.path.join(assets, "icon_512.png"))
    tray_icon(64).save(os.path.join(assets, "tray.png"))
    tray_icon(32).save(os.path.join(assets, "tray_32.png"))

    # Android 启动图标
    mipmaps = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    res = os.path.join(ROOT, "android", "app", "src", "main", "res")
    for folder, px in mipmaps.items():
        icon.resize((px, px), Image.LANCZOS).save(
            os.path.join(res, folder, "ic_launcher.png")
        )

    # Linux 桌面图标
    linux = os.path.join(ROOT, "linux", "assets")
    os.makedirs(linux, exist_ok=True)
    icon.resize((256, 256), Image.LANCZOS).save(os.path.join(linux, "et_mirror.png"))

    # Windows 图标（ICO）
    ico_sizes = [16, 24, 32, 48, 64, 128, 256]
    icon.save(
        os.path.join(ROOT, "windows", "runner", "resources", "app_icon.ico"),
        format="ICO",
        sizes=[(s, s) for s in ico_sizes],
    )
    print("icons generated")


if __name__ == "__main__":
    main()
