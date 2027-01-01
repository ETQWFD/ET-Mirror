#!/usr/bin/env python3
"""按 hicolor 主题规范生成多种尺寸的应用图标。

用法: make_icons.py <源图512.png> <hicolor根目录> <图标名>
"""
import sys
from pathlib import Path
from PIL import Image

SIZES = (16, 24, 32, 48, 64, 128, 256, 512)


def main() -> int:
    if len(sys.argv) != 4:
        print(__doc__)
        return 1
    src, hicolor, name = sys.argv[1], Path(sys.argv[2]), sys.argv[3]
    im = Image.open(src).convert('RGBA')
    for s in SIZES:
        out = hicolor / f'{s}x{s}' / 'apps' / f'{name}.png'
        out.parent.mkdir(parents=True, exist_ok=True)
        im.resize((s, s), Image.LANCZOS).save(out)
    print(f'icons written to {hicolor}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
