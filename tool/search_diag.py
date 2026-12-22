# -*- coding: utf-8 -*-
"""搜索侧诊断：结果页到底长什么样，bookList 该选谁。

toc 侧修好后，剩下的失败都在「搜不到」。分三种：
  A. 站点把无结果的搜索 302 回首页   → landingBook 把首页误当书页
  B. 搜索有结果，但 bookList 选择器选中的块里没有这本书
  C. 搜索结果页结构变了 / 需要 referer / cookie
"""
import json
import re
import sys
import urllib.parse

import net_get as N
import os
ROOT = os.path.dirname(os.path.abspath(__file__))


def diag(host, src, title):
    su = (src.get('searchUrl') or '')
    if not su:
        print('==' * 20)
        print(host, '| 没有 searchUrl')
        return
    su = su.replace('{{key}}', urllib.parse.quote(title))
    su = su.replace('{{keyGBK}}', urllib.parse.quote(title.encode('gbk', 'ignore')))
    print('==' * 20)
    print(host, '| searchUrl =', su)
    try:
        h = N.get(su)
    except Exception as e:
        print('  FETCH ERR', repr(e)[:90])
        return
    body = re.sub(r'\s+', '', h)
    print('  len=%d 含书名=%s' % (len(h), title in body))
    # 命中链接所在的块：往上找带 id/class 的最近祖先，统计频率
    from collections import Counter
    want = re.sub(r'\s+', '', title)
    hit_pos = []
    for m in re.finditer(r'<a[^>]+href=["\']([^"\']+)["\'][^>]*>(.*?)</a>', h, re.S):
        t = re.sub(r'\s+', '', re.sub(r'<[^>]+>', '', m.group(2)))
        if want and want in t:
            hit_pos.append((m.start(), m.group(1), t[:20]))
    print('  书名链接 %d 条：%s' % (len(hit_pos), hit_pos[:4]))
    if not hit_pos:
        # 看看是不是跳回了首页
        print('  title =', (re.search(r'<title[^>]*>(.*?)</title>', h, re.S) or ['', ''])[1][:60] if re.search(r'<title[^>]*>(.*?)</title>', h, re.S) else '?')
        return
    cnt = Counter()
    for pos, _, _ in hit_pos:
        seg = h[:pos]
        ms = list(re.finditer(r'<(div|ul|dl|ol|li|table|tbody|section)([^>]*)>', seg, re.I))
        for m in reversed(ms[-14:]):
            attrs = m.group(2)
            idm = re.search(r'id=["\']([^"\']+)["\']', attrs)
            clm = re.search(r'class=["\']([^"\']+)["\']', attrs)
            if idm:
                cnt['#' + idm.group(1)] += 1
                break
            if clm:
                cs = [c for c in clm.group(1).split()
                      if not re.match(r'^(w_|col-|row-|clear|mt|mb|pd)', c)]
                if cs:
                    cnt['.' + cs[0]] += 1
                    break
    print('  候选容器', cnt.most_common(6))
    old = (src.get('ruleSearch') or {}).get('bookList')
    print('  现有 bookList =', old)


def main():
    d = json.load(open(os.path.join(ROOT,'candidates_g4_fix.json'), encoding='utf-8'))
    rows = [json.loads(l) for l in open(os.path.join(ROOT,'verify_g5.jsonl'), encoding='utf-8')]
    bad = [r for r in rows if r.get('stage') in ('search-empty', 'toc-empty')]
    titles = ['宿命之环', '赤心巡天', '深空彼岸', '万古神帝']
    print('待诊 %d 条' % len(bad))
    for r in bad:
        h = r['host']
        src = d.get(h)
        if not src:
            continue
        # 用它自己 _probe.sample 也试一次，避免「站上没这几本」
        sample = (src.get('_probe') or {}).get('sample') or ''
        diag(h, src, sample or titles[0])


if __name__ == '__main__':
    main()