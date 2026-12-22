"""在截图里定位文字行 / 图标，输出可直接喂给 `adb shell input tap` 的真实坐标。

用途只有一个：模拟器冒烟测试时别再靠肉眼估坐标。
`adb exec-out screencap` 出来的是 1920x1080 的真实像素，但看图工具会缩放显示，
肉眼读数乘缩放比很不准，所以这里按行统计暗像素，直接把文本行的 y 区间算出来。

用法：
  python tool/probe_tap.py shot.png                 # 列出所有文本行 band
  python tool/probe_tap.py shot.png --from 600      # 只统计 y>=600 的区域
  python tool/probe_tap.py shot.png --box 1450 500 1650 700   # 找某矩形内暗像素中心
"""

import sys
from PIL import Image


def bands(path, y_from=0, y_to=None, x_from=0, x_to=None, thresh=120, min_count=3):
    im = Image.open(path).convert('L')
    w, h = im.size
    y_to = h if y_to is None else y_to
    x_to = w if x_to is None else x_to
    px = im.load()
    out, cur = [], None
    for y in range(y_from, min(y_to, h)):
        dark = 0
        for x in range(x_from, min(x_to, w), 2):
            if px[x, y] < thresh:
                dark += 1
        if dark >= min_count:
            cur = [y, y] if cur is None else [cur[0], y]
        elif cur is not None:
            out.append(tuple(cur))
            cur = None
    if cur is not None:
        out.append(tuple(cur))
    return out


def centroid(path, box, thresh=120):
    im = Image.open(path).convert('L')
    px = im.load()
    x0, y0, x1, y1 = box
    sx = sy = n = 0
    for y in range(y0, y1):
        for x in range(x0, x1):
            if px[x, y] < thresh:
                sx += x
                sy += y
                n += 1
    return (sx // n, sy // n, n) if n else (None, None, 0)


def main(argv):
    path = argv[1]
    if '--box' in argv:
        i = argv.index('--box')
        box = tuple(int(v) for v in argv[i + 1:i + 5])
        cx, cy, n = centroid(path, box)
        print(f'dark centroid x={cx} y={cy} pixels={n}')
        return
    y_from = 0
    if '--from' in argv:
        y_from = int(argv[argv.index('--from') + 1])
    for a, b in bands(path, y_from=y_from):
        print(f'band y={a}-{b} center={(a + b) // 2} h={b - a + 1}')


if __name__ == '__main__':
    main(sys.argv)
