#!/usr/bin/env python3
"""ETOS Mirror 角色专属图标生成器。

- 服务端：手机向外发送信号（手机 + 右上信号波）
- 客户端：屏幕接收信号（显示器 + 左上信号波 + 接收箭头）

由 3x 超采样绘制后统一导出：
  assets/icon_512_server.png / assets/icon_512_client.png
  assets/icon_server.png / assets/icon_client.png (1024)
  assets/tray_server.png / tray_server_32.png 等（64/32）
  linux 角色图标 assets/linux_icon_{role}_512.png
  Windows 多尺寸 .ico：assets/icons/windows/{server,client}.ico
  Android mipmap 各密度：android/app/src/{server,client}/res/mipmap-*/ic_launcher.png
"""
from pathlib import Path
import math
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]
S = 3               # 超采样倍数
BASE = 1024         # 逻辑画布尺寸
W = BASE * S

TOP = (52, 140, 255)     # #348CFF
BOTTOM = (24, 92, 224)   # #185CE0
WHITE = (255, 255, 255, 255)


def sc(v):
    return int(round(v * S))


def rounded_bg():
    # 垂直渐变 + 大圆角蒙版（与 1.1.0 的蓝色圆角方形品牌风格一致）
    grad = Image.new('RGBA', (W, W))
    px = grad.load()
    for y in range(W):
        t = y / max(1, W - 1)
        r = int(round(TOP[0] + (BOTTOM[0] - TOP[0]) * t))
        g = int(round(TOP[1] + (BOTTOM[1] - TOP[1]) * t))
        b = int(round(TOP[2] + (BOTTOM[2] - TOP[2]) * t))
        for x in range(0, W):
            px[x, y] = (r, g, b, 255)
    mask = Image.new('L', (W, W), 0)
    md = ImageDraw.Draw(mask)
    md.rounded_rectangle([0, 0, W - 1, W - 1], radius=sc(224), fill=255)
    out = Image.new('RGBA', (W, W), (0, 0, 0, 0))
    out.paste(grad, (0, 0), mask)
    return out


def stroke_arc(draw, cx, cy, r, start_deg, end_deg, width, color=WHITE):
    """圆头圆弧：PIL 的 arc 线帽是平的，端点补圆形成圆头。"""
    box = [sc(cx - r), sc(cy - r), sc(cx + r), sc(cy + r)]
    draw.arc(box, start=start_deg, end=end_deg, fill=color, width=sc(width))
    half = width / 2
    for ang in (start_deg, end_deg):
        a = math.radians(ang)
        ex = cx + r * math.cos(a)
        ey = cy + r * math.sin(a)
        draw.ellipse(
            [sc(ex - half), sc(ey - half), sc(ex + half), sc(ey + half)],
            fill=color,
        )


def draw_server_glyph(draw):
    # 手机轮廓
    draw.rounded_rectangle(
        [sc(248), sc(342), sc(550), sc(862)],
        radius=sc(64),
        outline=WHITE,
        width=sc(46),
    )
    # 听筒 + 底部手势条，强化“手机”识别
    draw.rounded_rectangle(
        [sc(352), sc(412), sc(446), sc(430)], radius=sc(9), fill=WHITE
    )
    draw.rounded_rectangle(
        [sc(356), sc(786), sc(442), sc(802)], radius=sc(8), fill=WHITE
    )
    # 从手机右上角向外发出的三层信号波
    cx, cy = 546, 364
    for r in (92, 168, 244):
        stroke_arc(draw, cx, cy, r, 258, 346, 44)


def draw_client_glyph(draw):
    # 显示器轮廓
    draw.rounded_rectangle(
        [sc(366), sc(432), sc(862), sc(700)],
        radius=sc(48),
        outline=WHITE,
        width=sc(44),
    )
    # 支架与底座
    draw.rounded_rectangle(
        [sc(578), sc(696), sc(652), sc(786)], radius=sc(10), fill=WHITE
    )
    draw.rounded_rectangle(
        [sc(478), sc(780), sc(752), sc(818)], radius=sc(19), fill=WHITE
    )
    # 屏幕内的“接收”向下箭头
    # 箭杆
    draw.rounded_rectangle(
        [sc(592), sc(494), sc(636), sc(606)], radius=sc(12), fill=WHITE
    )
    # 箭头
    draw.polygon(
        [
            (sc(552), sc(590)),
            (sc(676), sc(590)),
            (sc(614), sc(662)),
        ],
        fill=WHITE,
    )
    # 从左上方向显示器接收的三层信号波
    cx, cy = 412, 452
    for r in (92, 168, 244):
        stroke_arc(draw, cx, cy, r, 190, 278, 44)


def make_master(role: str) -> Image.Image:
    img = rounded_bg()
    draw = ImageDraw.Draw(img)
    if role == 'server':
        draw_server_glyph(draw)
    else:
        draw_client_glyph(draw)
    return img.resize((BASE, BASE), Image.LANCZOS)


def save_resized(master: Image.Image, size: int, path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    master.resize((size, size), Image.LANCZOS).save(path, optimize=True)


def main():
    for role in ('server', 'client'):
        master = make_master(role)
        master.save(ROOT / f'assets/icon_{role}.png', optimize=True)
        save_resized(master, 512, ROOT / f'assets/icon_512_{role}.png')
        save_resized(master, 64, ROOT / f'assets/tray_{role}.png')
        save_resized(master, 32, ROOT / f'assets/tray_{role}_32.png')
        save_resized(master, 512, ROOT / f'assets/icon_512_{role}.png')
        save_resized(master, 512, ROOT / f'assets/linux_icon_{role}_512.png')

        ico_path = ROOT / 'assets/icons/windows' / f'{role}.ico'
        ico_path.parent.mkdir(parents=True, exist_ok=True)
        master.save(
            ico_path,
            format='ICO',
            sizes=[(256, 256), (128, 128), (64, 64), (48, 48), (32, 32), (16, 16)],
        )

        mipmaps = {
            'mdpi': 48,
            'hdpi': 72,
            'xhdpi': 96,
            'xxhdpi': 144,
            'xxxhdpi': 192,
        }
        for density, size in mipmaps.items():
            out = ROOT / f'android/app/src/{role}/res/mipmap-{density}/ic_launcher.png'
            save_resized(master, size, out)

    print('role icons generated.')


if __name__ == '__main__':
    main()
