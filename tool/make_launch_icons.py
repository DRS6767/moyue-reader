# -*- coding: utf-8 -*-
"""生成 Android 启动画面用的浅色模式图标（`mipmap-*/launch_icon.png`）。

    python tool/make_launch_icons.py

【为什么单独一个脚本，而不是并进 make_icons.py】
`make_icons.py` 产的是**桌面 / 启动器**图标（ic_launcher*），那些图标用户会
长时间盯着，配色不能动。启动画面图标只存在 200~300ms，唯一目标是「在启动
底色上能读出形状」。两者的取舍不同，分开写才不会互相牵制。

【这一版改了什么（v1.32.7）】
之前浅色模式的启动图标是把整块主体**压成深灰**（白面 224→93）。理由是
「白主体放在 #F2F2F7 上撞色 59%，看不清」。用户实测后指出：白猫白书变成了
灰色，观感就是「给我用了深色模式那张图标」。

现在换一条路：**主体一个像素都不动**（白还是白、暖色还是暖色），只把外轮廓
加深加粗。白面在浅底上本来就是一整片，但有了清楚的边，形状完全读得出来 ——
像白纸上的铅笔线稿，而不是一坨灰。

深色模式那份（`drawable-night/launch_icon.xml` → `ic_launcher_foreground`）
不动：黑底配白主体本来就是 0% 撞色。
"""
import os

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'assets', 'icon', 'app_icon_source.png')
RES = os.path.join(ROOT, 'android', 'app', 'src', 'main', 'res')

# 描边：比 make_icons.py 的 (178,152,114)@235 更深更实。
# 深到能在 #F2F2F7 上把白面圈住，又不到「黑色勾边」那种廉价感。
OUTLINE_COLOR = (118, 96, 72)
OUTLINE_ALPHA = 255
OUTLINE_RATIO = 0.026

# 108dp 画布边长（自适应图标口径，与 ic_launcher_foreground 一致）
DENSITIES = {
    'mdpi': 108,
    'hdpi': 162,
    'xhdpi': 216,
    'xxhdpi': 324,
    'xxxhdpi': 432,
}

# 与 make_icons.py 的 SCALE_FOREGROUND 保持一致：主体占 72dp 安全区
SCALE = 0.68


def load_subject():
    im = Image.open(SRC).convert('RGBA')
    bbox = im.getchannel('A').point(lambda v: 255 if v > 8 else 0).getbbox()
    if bbox:
        im = im.crop(bbox)
    return im


def with_outline(art):
    """在 art 的不透明区域**外侧**加一圈实描边，不改任何原像素。"""
    alpha = art.getchannel('A')
    radius = max(1, int(round(art.width * OUTLINE_RATIO)))
    grow = 2 * radius + 1
    dilated = alpha.filter(ImageFilter.MaxFilter(grow))
    ring = ImageChops.subtract(dilated, alpha)
    # 柔一点点边：硬边在缩放到 108px 时会有锯齿
    ring = ring.filter(ImageFilter.GaussianBlur(max(0.4, radius * 0.25)))
    ring = ring.point(lambda v: int(v * OUTLINE_ALPHA / 255))
    layer = Image.new('RGBA', art.size, OUTLINE_COLOR + (0,))
    layer.putalpha(ring)
    out = Image.new('RGBA', art.size, (0, 0, 0, 0))
    out.alpha_composite(layer)
    out.alpha_composite(art)
    return out


def draw_on(size, subject):
    canvas = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    box = size * SCALE
    ratio = min(box / subject.width, box / subject.height)
    w = max(1, int(round(subject.width * ratio)))
    h = max(1, int(round(subject.height * ratio)))
    resized = subject.resize((w, h), Image.LANCZOS)
    pad = max(2, int(size * OUTLINE_RATIO) + 2)
    padded = Image.new('RGBA', (w + 2 * pad, h + 2 * pad), (0, 0, 0, 0))
    padded.alpha_composite(resized, (pad, pad))
    art = with_outline(padded)
    canvas.alpha_composite(
        art, ((size - art.width) // 2, (size - art.height) // 2)
    )
    return canvas


def main():
    subject = load_subject()
    print('主体尺寸', subject.size)
    for density, size in DENSITIES.items():
        d = os.path.join(RES, 'mipmap-' + density)
        os.makedirs(d, exist_ok=True)
        out = os.path.join(d, 'launch_icon.png')
        draw_on(size, subject).save(out)
        print('✓', density, size, 'px')
    print('\n浅色模式启动图标已更新：主体保持原色，仅加深外轮廓。')


if __name__ == '__main__':
    main()