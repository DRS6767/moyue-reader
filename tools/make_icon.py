# -*- coding: utf-8 -*-
"""生成「墨阅」应用图标：墨绿底 + 白色「阅」字。"""
import os
from PIL import Image, ImageDraw, ImageFont

RES = r"D:\NovelApp\android\app\src\main\res"
INK = (47, 75, 68, 255)      # #2F4B44
PAPER = (251, 250, 247, 255)  # #FBFAF7

FONT_CANDIDATES = [
    r"C:\Windows\Fonts\msyhbd.ttc",
    r"C:\Windows\Fonts\msyh.ttc",
    r"C:\Windows\Fonts\simhei.ttf",
    r"C:\Windows\Fonts\simsun.ttc",
]


def pick_font():
    for f in FONT_CANDIDATES:
        if os.path.exists(f):
            return f
    raise SystemExit("找不到中文字体")


def draw_glyph(size, bg, fg, glyph="阅", scale=0.56, pad_ratio=0.0):
    img = Image.new("RGBA", (size, size), bg if bg else (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    font = ImageFont.truetype(pick_font(), int(size * scale))
    box = d.textbbox((0, 0), glyph, font=font)
    w, h = box[2] - box[0], box[3] - box[1]
    x = (size - w) / 2 - box[0]
    y = (size - h) / 2 - box[1]
    d.text((x, y), glyph, font=font, fill=fg)
    return img


def rounded(img, radius_ratio=0.22):
    """给整个图加圆角（用于 legacy icon，Android 会再裁一次）"""
    w, h = img.size
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, w, h), radius=int(w * radius_ratio), fill=255)
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    out.paste(img, (0, 0), mask)
    return out


def main():
    # 1) legacy 图标（各密度）
    base = draw_glyph(1024, INK, PAPER)
    base_round = base
    for dens, px in [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
                     ("xxhdpi", 144), ("xxxhdpi", 192)]:
        d = os.path.join(RES, f"mipmap-{dens}")
        os.makedirs(d, exist_ok=True)
        base_round.resize((px, px), Image.LANCZOS).save(
            os.path.join(d, "ic_launcher.png"))
        # 圆形版本
        w = px
        mask = Image.new("L", (w, w), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, w, w), fill=255)
        circ = Image.new("RGBA", (w, w), (0, 0, 0, 0))
        circ.paste(base_round.resize((w, w), Image.LANCZOS), (0, 0), mask)
        circ.save(os.path.join(d, "ic_launcher_round.png"))

    # 2) adaptive icon（Android 8+）
    fg_size = 432  # 108dp 画布，前景安全区约 66%
    fg = Image.new("RGBA", (fg_size, fg_size), (0, 0, 0, 0))
    glyph = draw_glyph(fg_size, None, PAPER, scale=0.42)
    fg = Image.alpha_composite(fg, glyph)

    anydpi = os.path.join(RES, "mipmap-anydpi-v26")
    os.makedirs(anydpi, exist_ok=True)
    for d, px in [("mdpi", 108), ("hdpi", 162), ("xhdpi", 216),
                  ("xxhdpi", 324), ("xxxhdpi", 432)]:
        dd = os.path.join(RES, f"mipmap-{d}")
        os.makedirs(dd, exist_ok=True)
        fg.resize((px, px), Image.LANCZOS).save(
            os.path.join(dd, "ic_launcher_foreground.png"))

    # 背景色
    with open(os.path.join(RES, "values", "ic_launcher_background.xml"), "w",
              encoding="utf-8") as f:
        f.write('<?xml version="1.0" encoding="utf-8"?>\n'
                '<resources>\n'
                '    <color name="ic_launcher_background">#2F4B44</color>\n'
                '</resources>\n')

    xml = '''<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
    <monochrome android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
'''
    with open(os.path.join(anydpi, "ic_launcher.xml"), "w", encoding="utf-8") as f:
        f.write(xml)

    # 预览图，方便检查
    base.resize((256, 256), Image.LANCZOS).save(r"D:\NovelApp\build\icon_preview.png")
    print("图标生成完成")


if __name__ == "__main__":
    os.makedirs(r"D:\NovelApp\build", exist_ok=True)
    main()
