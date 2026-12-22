#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把几张界面截图拼成一张联络表（contact sheet），一次看多屏。
截图来自 CI 的界面截图任务（ci-screens 分支的 shots/）；一张一张读很费上下文，先拼起来通览，
再单独放大有问题的那几张。需要 Pillow（pip install pillow）。

用法（仓库根目录）：python -I tools/contact_sheet.py <输出.png> <每行列数> <图1> <图2> ...
每张图等比缩到高度 1280（--height=N 改高度），下方留一条写文件名的灰条。"""
import os
import sys

from PIL import Image, ImageDraw, ImageFont

args = [a for a in sys.argv[1:] if not a.startswith("--height=")]
height = 1280
for a in sys.argv[1:]:
    if a.startswith("--height="):
        height = int(a.split("=", 1)[1])
if len(args) < 3:
    sys.exit(__doc__)
out, cols, files = args[0], int(args[1]), args[2:]
if cols <= 0:
    sys.exit("每行列数必须是正整数")
if height <= 0:
    sys.exit("--height 必须是正整数")
gap, label_h = 12, 34
tiles = []
for path in files:
    with Image.open(path) as opened:
        image = opened.convert("RGB")
    scale = height / image.height
    tiles.append((os.path.splitext(os.path.basename(path))[0], image.resize((round(image.width * scale), height), Image.LANCZOS)))
if not tiles:
    sys.exit("没有图")
tile_w = max(t[1].width for t in tiles)
rows = (len(tiles) + cols - 1) // cols
sheet = Image.new("RGB", (cols * tile_w + (cols + 1) * gap, rows * (height + label_h) + (rows + 1) * gap), (40, 40, 46))
draw = ImageDraw.Draw(sheet)


def load_label_font(size: int):
    """标签字体：按平台找一款带中文的常见字体（截图文件名是中文），都找不到退回默认字体"""
    candidates = [
        "msyh.ttc", "msyhbd.ttc", "simhei.ttf",                       # Windows
        "/System/Library/Fonts/PingFang.ttc",                         # macOS
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",     # Linux
        "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    ]
    for candidate in candidates:
        try:
            return ImageFont.truetype(candidate, size)
        except Exception:  # noqa: BLE001
            continue
    return ImageFont.load_default()


font = load_label_font(22)
for index, (name, image) in enumerate(tiles):
    x = gap + (index % cols) * (tile_w + gap)
    y = gap + (index // cols) * (height + label_h + gap)
    sheet.paste(image, (x, y))
    draw.text((x + 6, y + height + 4), name, fill=(235, 235, 240), font=font)
sheet.save(out, optimize=True)
sys.stdout.buffer.write(f"{out}: {sheet.width}x{sheet.height}, {len(tiles)} 张\n".encode("utf-8"))
