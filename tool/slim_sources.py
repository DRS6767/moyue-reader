"""把书源 JSON 里「应用根本不会读」的字段剃掉，减小包体。

【为什么要剃】
`sources_pack.json` 是从公开 Legado 源集合筛出来的，带着 Legado 全家的字段。
本应用 `BookSource.fromJson`（lib/data/models.dart）只认下面这张白名单，
其余字段读都不读 —— 但它们实打实占着体积：

    字段            条数    占用
    exploreUrl       786   1534 KB   ← 发现页，本应用没有这个功能
    ruleExplore     1152    148 KB
    header           309     44 KB
    ------------------------------
    合计约 1.7 MB（原文件 3.2 MB 的一半）

用法：
  python tool/slim_sources.py assets/sources_pack.json assets/sources_extra.json
  python tool/slim_sources.py --dry assets/sources_pack.json
"""

import io
import json
import os
import sys

# 与 BookSource.fromJson 一一对应；加字段时两边一起改。
KEEP = [
    'bookSourceName', 'bookSourceUrl', 'bookSourceGroup', 'bookSourceComment',
    'enabled', 'mediaType', 'bookSourceType',
    'searchUrl', 'ruleSearch', 'ruleBookInfo', 'ruleToc', 'ruleContent',
    'cleanTxt', 'cleanTag', 'paragraphTag', 'paragraphTagClosed',
    'jsLib', 'tocUrl', 'tocIdPattern',
    'needsLogin', 'optionalLogin', 'loginUrl', 'goSite',
    'mirrorUrls', 'selectedMirror', 'retiredAt',
]


def slim_one(src: dict) -> dict:
    out = {}
    for k in KEEP:
        if k in src:
            v = src[k]
            # 空字符串 / 空容器与「没有这个键」等价，省掉。
            if v is None or v == '' or v == {} or v == [] or v is False:
                if k in ('enabled',):
                    out[k] = False
                continue
            out[k] = v
    # enabled=true 是默认值，但显式写出来更利于人工核对，保留。
    out.setdefault('enabled', True)
    return out


def main(argv):
    dry = '--dry' in argv
    paths = [a for a in argv if not a.startswith('--')]
    total_before = total_after = 0
    for p in paths:
        raw = io.open(p, encoding='utf-8').read()
        data = json.loads(raw)
        if not isinstance(data, list):
            print(f'跳过（不是数组）：{p}')
            continue
        slimmed = [slim_one(s) for s in data]
        new = json.dumps(slimmed, ensure_ascii=False, separators=(',', ':'))
        before = len(raw.encode('utf-8'))
        after = len(new.encode('utf-8'))
        total_before += before
        total_after += after
        drop = before - after
        print(f'{p}: {len(data)} 条  {before/1024/1024:.2f} MB → '
              f'{after/1024/1024:.2f} MB  (省 {drop/1024:.0f} KB, '
              f'{drop*100.0/before:.0f}%)')
        if not dry and drop > 0:
            tmp = p + '.tmp'
            io.open(tmp, 'w', encoding='utf-8', newline='\n').write(new)
            os.replace(tmp, p)
    if len(paths) > 1:
        print(f'合计：{total_before/1024/1024:.2f} MB → '
              f'{total_after/1024/1024:.2f} MB'
              f'（省 {(total_before-total_after)/1024:.0f} KB）')


if __name__ == '__main__':
    main(sys.argv[1:])
