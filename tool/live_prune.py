# -*- coding: utf-8 -*-
"""清掉 sources_live.json 里「验过了但其实只有几章」的源。

为什么必须清：验收时 `loadToc` 拿到 4 章、30 章、38 章就算 `ok` 了（只要不是 0），
但那不代表源能用。真机翻页只有几章就到底，用户会当成「这源坏了」。判据定在
**100 章**：长篇网文少于此数基本是「分卷页 / 懒加载目录」，App 没有 JS，
拿不到后面的章节。

同时修书名污染：`book_name` 会从 <title> 里取到「XX章节列表」这种尾巴，
之前只剃了「最新章节」，这批（cuoceng）漏了。
"""
import io
import json
import os
import re
import sys

MIN_CH = 100
TAIL = re.compile(
    r'\s*(?:最新章节更新列表|最新章节列表|最新章节|全文阅读|无弹窗|免费阅读|'
    r'章节列表|章节目录|全部章节|目录)\s*')


def clean_title(t):
    t = TAIL.sub('', t or '').strip()
    return re.sub(r'\s+', ' ', t).strip()


def main(argv):
    paths = [a for a in argv if not a.startswith('--')]
    p = paths[0] if paths else os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        'assets', 'sources_live.json')
    d = json.load(io.open(p, encoding='utf-8'))
    keep, drop = [], []
    for s in d:
        c = s.get('bookSourceComment') or ''
        m = re.search(r'目录 (\d+) 章', c)
        n = int(m.group(1)) if m else -1
        if 0 <= n < MIN_CH:
            drop.append((s.get('bookSourceUrl'), n, s.get('bookSourceName')))
            continue
        # 顺手把名字里被污染的搜索词清掉（只影响注释，不影响规则）
        s['bookSourceComment'] = re.sub(
            r'搜「[^」]*」', lambda mm: '搜「%s」' % clean_title(
                mm.group(0)[2:-1]), c)
        keep.append(s)

    if '--dry' in argv:
        print('将删 %d 条：' % len(drop))
        for u, n, nm in drop:
            print('  %-40s %-4d章  %s' % (u, n, nm))
        return
    json.dump(keep, io.open(p, 'w', encoding='utf-8'), ensure_ascii=False,
              indent=2)
    print('保留 %d 条，删掉 %d 条（< %d 章）' % (len(keep), len(drop), MIN_CH))
    for u, n, nm in drop:
        print('  - %-40s %-4d章' % (u, n))


if __name__ == '__main__':
    main(sys.argv[1:])