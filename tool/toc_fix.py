# -*- coding: utf-8 -*-
"""按书页反推真目录容器，修掉 `#list dd a` 这类「模板伪选择器」。

背景：autosrc4.pick_toc 拿 TOC_SELECTORS 的**首段**当关键词去页面上找块，
找到了就返回**原模板字符串**。`#list dd a` 的 token 是 `list`，它命中了
txtshuku 的 `<div id="readerlist">`，于是规则里写下了 `#list dd a` ——
而页面上根本没有 `#list`。App 拿它去选，永远是 0 章（toc-empty）。

这里做三件事：
  1. 从书页反推**真实**容器（`#readerlist` / `.book_con_list` / `.section-list`）；
  2. 拿同一站的**第二本书页**复验，两页都覆盖 ≥30 章才算通用；
  3. 只改 `ruleToc.chapterList`，其余字段原样保留。
"""
import io
import json
import re
import sys
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed

import net_get
import toc_probe


def pick(url):
    """返回 (选择器, 章节数, 链接数)；书页打不开就回 ('' , 0, 0)。"""
    try:
        h = net_get.get(url)
    except Exception:
        return '', 0, 0
    sel, nl, nc, _top = toc_probe.pick(h)
    return (sel or ''), nc, nl


def fix_one(src):
    host = src.get('bookSourceUrl') or ''
    probe = src.get('_probe') or {}
    toc_url = probe.get('tocUrl') or ''
    if not toc_url:
        return None
    sel1, nc1, nl1 = pick(toc_url)
    if nc1 < 30:
        return None
    sel1 = sel1 + ' a'
    # 第二本书页：同一站另一本书，验这个选择器是不是全站通用。
    # 拿不到 tocUrl2 就只认第一页，但把证据写进 _probe 里，别装作验过两页。
    second = probe.get('tocUrl2') or ''
    nc2 = -1
    if second:
        sel2, nc2, _ = pick(second)
        if nc2 < 30 or (sel2 + ' a') != sel1:
            return None
    old = (src.get('ruleToc') or {}).get('chapterList') or ''
    if old == sel1 and nc2 < 30:
        return None
    out = dict(src)
    rt = dict(src.get('ruleToc') or {})
    rt['chapterList'] = sel1
    rt.setdefault('chapterName', 'text')
    rt.setdefault('chapterUrl', 'href')
    out['ruleToc'] = rt
    p = dict(probe)
    p['tocFix'] = {'old': old, 'new': sel1, 'ch1': nc1, 'ch2': nc2}
    out['_probe'] = p
    return out


def main(argv):
    raw = json.load(io.open(argv[1], encoding='utf-8'))
    items = (list(raw.items()) if isinstance(raw, dict)
             else [(x['bookSourceUrl'], x) for x in raw])
    n = len(items)
    # 结果按**下标**放回，别 append —— 并发完成顺序和 items 顺序不一样，
    # append 完再 zip 会把源挂到别的 key 上（第一版就是这么错位的）。
    out = [s for _k, s in items]
    lock = threading.Lock()
    fixed = 0
    with ThreadPoolExecutor(max_workers=16) as ex:
        futs = {ex.submit(fix_one, s): i for i, (_k, s) in enumerate(items)}
        for f in as_completed(futs):
            i = futs[f]
            k, s = items[i]
            try:
                r = f.result()
            except Exception as e:
                r = None
                print('ERR', k, repr(e)[:80], flush=True)
            with lock:
                out[i] = r if r else s
                if r:
                    fixed += 1
                    p = r['_probe']['tocFix']
                    print('FIX %-26s %-22s → %-22s ch=%d/%d'
                          % (k, p['old'], p['new'], p['ch1'], p['ch2']), flush=True)
    print('修了 %d / %d' % (fixed, n))
    if isinstance(raw, dict):
        json.dump({k: v for (k, _s), v in zip(items, out)},
                  io.open(argv[2], 'w', encoding='utf-8'), ensure_ascii=False,
                  indent=1)
    else:
        json.dump(out, io.open(argv[2], 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main(sys.argv)