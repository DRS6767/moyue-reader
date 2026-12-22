# -*- coding: utf-8 -*-
"""从 assets/icon/app_icon_source.png 生成 Android 全套启动图标。

源图是 2048×2048 的透明 PNG（背景 alpha=0），主体（书 + 猫头）约 1572×1479。
本脚本做缩放、留白，并给主体外轮廓描一圈极淡的暖色边：

    python tool/make_icons.py

为什么要描边：图标背景按需求做成透明，Pixel 等启动器会把透明背景渲染成**白色**
圆底，而书页本身是米白，两者叠在一起就只剩猫头浮在白圆里、书的形状完全消失。
描边不改配色、不裁图，只是让白书页在浅色桌面上也有边界。

生成：
    res/mipmap-*/ic_launcher.png          传统方形图标（启动器自己加圆角）
    res/mipmap-*/ic_launcher_round.png    圆形图标（圆形遮罩裁切）
    res/mipmap-*/ic_launcher_foreground.png  Android 8+ 自适应图标前景（108dp 画布，含安全区留白）
"""
import os
from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'assets', 'icon', 'app_icon_source.png')
RES = os.path.join(ROOT, 'android', 'app', 'src', 'main', 'res')

# 描边：暖米灰，透明度低，只为了让白书页和浅底分开
OUTLINE_COLOR = (178, 152, 114)
OUTLINE_ALPHA = 235
OUTLINE_RATIO = 0.021  # 相对主体宽的描边半径比例

# 各密度：传统图标边长 / 自适应图标 108dp 画布边长
DENSITIES = {
    'mdpi': (48, 108),
    'hdpi': (72, 162),
    'xhdpi': (96, 216),
    'xxhdpi': (144, 324),
    'xxxhdpi': (192, 432),
}

# 主体在不同图层里占画布的比例。自适应图标的安全区是 72/108 = 66.7%，
# 主体比安全区略大一点点（68%）既能填满视觉又不会被圆形遮罩切掉太多。
SCALE_LEGACY = 0.88      # 传统方形图标：留 6% 边
SCALE_ROUND = 0.66       # 圆形图标：内容要整个落在圆内（对角也安全）
SCALE_FOREGROUND = 0.68  # 自适应图标前景：对应 72dp 安全区


def load_subject():
    im = Image.open(SRC).convert('RGBA')
    bbox = im.getchannel('A').point(lambda v: 255 if v > 8 else 0).getbbox()
    if bbox:
        im = im.crop(bbox)
    return im


def with_outline(art):
    """在 art 的不透明区域外扩一圈淡描边（只加在外侧，不覆盖原像素）。"""
    alpha = art.getchannel('A')
    # 描边宽度按主体尺寸取整，最小 1px：48px 的小图标不会被糊成一圈厚边
    radius = max(1, int(round(art.width * OUTLINE_RATIO)))
    grow = 2 * radius + 1
    dilated = alpha.filter(ImageFilter.MaxFilter(grow))
    ring = ImageChops.subtract(dilated, alpha)
    # 描边向外柔和一点，避免硬边
    ring = ring.filter(ImageFilter.GaussianBlur(max(0.5, radius * 0.35)))
    ring = ring.point(lambda v: int(v * OUTLINE_ALPHA / 255))
    layer = Image.new('RGBA', art.size, OUTLINE_COLOR + (0,))
    layer.putalpha(ring)
    out = Image.new('RGBA', art.size, (0, 0, 0, 0))
    out.alpha_composite(layer)
    out.alpha_composite(art)
    return out


def draw_on(size, subject, scale, circle=False):
    """把主体按 scale 缩放后居中贴到 size×size 的透明画布上。"""
    canvas = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    box = size * scale
    ratio = min(box / subject.width, box / subject.height)
    w = max(1, int(round(subject.width * ratio)))
    h = max(1, int(round(subject.height * ratio)))
    resized = subject.resize((w, h), Image.LANCZOS)
    # 先加一圈透明边，描边才有地方长，否则会被裁掉
    pad = max(2, int(size * OUTLINE_RATIO) + 2)
    padded = Image.new('RGBA', (w + 2 * pad, h + 2 * pad), (0, 0, 0, 0))
    padded.alpha_composite(resized, (pad, pad))
    art = with_outline(padded)
    canvas.alpha_composite(art, ((size - art.width) // 2,
                                 (size - art.height) // 2))

    if circle:
        # 圆形遮罩：4× 超采样后缩放，边缘不会有锯齿
        big = 4 * size
        mask = Image.new('L', (big, big), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, big - 1, big - 1), fill=255)
        mask = mask.resize((size, size), Image.LANCZOS)
        canvas.putalpha(Image.composite(canvas.getchannel('A'),
                                        Image.new('L', (size, size), 0), mask))
    return canvas


def main():
    subject = load_subject()
    print('主体尺寸', subject.size)
    for density, (legacy, adaptive) in DENSITIES.items():
        d = os.path.join(RES, 'mipmap-' + density)
        os.makedirs(d, exist_ok=True)
        draw_on(legacy, subject, SCALE_LEGACY).save(os.path.join(d, 'ic_launcher.png'))
        draw_on(legacy, subject, SCALE_ROUND, circle=True).save(
            os.path.join(d, 'ic_launcher_round.png'))
        draw_on(adaptive, subject, SCALE_FOREGROUND).save(
            os.path.join(d, 'ic_launcher_foreground.png'))
        print('✓', density, legacy, '/', adaptive)


if __name__ == '__main__':
    main()
