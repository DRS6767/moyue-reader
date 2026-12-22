# -*- coding: utf-8 -*-
"""把实网验收通过的源并进 assets/sources_live.json。

只收 `stage == 'ok'` 的 —— 也就是「搜到了这本书 + 目录 ≥30 章 + 首章正文过质量
检查」这一整条链路都跑通的。`search-ok`（只搜到、没验到正文）不进：上一轮就是
把只搜到东西的源当成可用，用户点进去才发现是空壳。

每条都带 bookSourceComment，写清：验的哪本书、多少章、质量分、目录选择器是
怎么来的（反推的真实容器，不是模板猜的）。
"""
import io
import json
import os
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
ASSETS = os.path.join(os.path.dirname(ROOT), 'assets')


def build(src, row):
    probe = src.get('_probe') or {}
    host = row['host']
    toc = src.get('ruleToc') or {}
    rs = src.get('ruleSearch') or {}
    fix = probe.get('tocFix') or {}
    bl = probe.get('blFix') or {}
    ch = row.get('toc')
    sel = toc.get('chapterList') or ''
    note = (
        'v1.26.96 实网验收：搜「%s」命中《%s》，目录 %s 章（%s），'
        '首章 %s 字、质量分 %s。'
    ) % (row.get('title') or '', row.get('book') or '', ch, sel,
         row.get('chars') or 0, row.get('score') or 0)
    if fix.get('new'):
        note += '目录选择器由书页反推（旧值 %s 在页面上并不存在）。' % (fix.get('old') or '空')
    if bl.get('new'):
        note += '搜索结果条目由结果页反推为 %s。' % bl['new']
    toc_url = probe.get('tocUrl') or ''
    if toc_url:
        note += '目录地址固定为 %s（搜索结果常落在「最新章节」页，只有 4~5 章）。' % toc_url
    out = {
        'bookSourceName': '%s · 实网验收' % host,
        'bookSourceUrl': src.get('bookSourceUrl') or '',
        'bookSourceGroup': '实网验证 · 可搜可扒',
        'bookSourceType': 0,
        'bookSourceComment': note,
        'enabled': True,
        'searchUrl': src.get('searchUrl') or '',
        'ruleSearch': {
            'bookList': rs.get('bookList') or '',
            'name': rs.get('name') or 'text',
            'bookUrl': rs.get('bookUrl') or 'href',
        },
        'ruleToc': {
            'chapterList': sel,
            'chapterName': toc.get('chapterName') or 'text',
            'chapterUrl': toc.get('chapterUrl') or 'href',
        },
        'ruleContent': {
            'content': (src.get('ruleContent') or {}).get('content') or '',
        },
        '_verify': {
            'title': row.get('title'),
            'book': row.get('book'),
            'toc': ch,
            'chars': row.get('chars'),
            'score': row.get('score'),
            'issues': row.get('issues'),
        },
    }
    # 搜索命中的若是「最新章节」页（目录只有几章），必须用测出来的真目录页
    # 覆盖。判据：验收时 toc 少于 100 而 probe 记着 tocUrl —— 那是 Python 侧
    # 从书页反推时拿到全量目录的那个地址。
    if toc_url and 0 < ch < 100:
        out['tocUrl'] = toc_url
    # toc_url_fix 补的是**全站通用**的形态：tocUrl 里带 %s，tocIdPattern 从
    # 每本书自己的 bookUrl 抽 id 填进去。这两项必须成对写，只写 tocUrl 会把
    # 全站所有书的目录都指向同一本。
    pat = src.get('tocIdPattern') or ''
    if pat and src.get('tocUrl'):
        out['tocUrl'] = src['tocUrl']
        out['tocIdPattern'] = pat
    return out


def main(argv):
    cand_path, verify_path = argv[1], argv[2]
    min_ch = 100
    for a in argv:
        if a.startswith('--min='):
            min_ch = int(a.split('=')[1])
    cand = json.load(io.open(cand_path, encoding='utf-8'))
    rows = [json.loads(l) for l in io.open(verify_path, encoding='utf-8') if l.strip()]
    # 只收「真能用」的：ok = 搜到这本 + 目录 + 首章正文过质量检查。
    # 光能搜到（search-ok）不算 —— 用户点进去可能只有几章甚至空壳。
    ok = [r for r in rows if r.get('stage') == 'ok'
          and (r.get('toc') or 0) >= min_ch]

    live_path = os.path.join(ASSETS, 'sources_live.json')
    live = json.load(io.open(live_path, encoding='utf-8'))
    have = {s.get('bookSourceUrl', '').rstrip('/').lower() for s in live}

    added, skipped = [], 0
    for r in ok:
        h = r['host']
        # 候选表按 host 键；没有就按 bookSourceUrl 的 host 找
        src = cand.get(h)
        if not src:
            for v in cand.values():
                if (v.get('bookSourceUrl') or '').lower().find(h) >= 0:
                    src = v
                    break
        if not src:
            print('MISS', h)
            skipped += 1
            continue
        u = (src.get('bookSourceUrl') or '').rstrip('/').lower()
        if u in have:
            print('DUP ', h)
            skipped += 1
            continue
        s = build(src, r)
        # _verify 是工具旁路数据，App 的 BookSource 不读它；留着便于下次复检，
        # 但导出给用户的包里不该有 —— 这里留在 assets 里，UI 不展示。
        added.append(s)
        have.add(u)
        print('ADD %-22s %-6s章 %-5s %s' % (h, r.get('toc'), r.get('score'),
                                           (r.get('book') or '')[:18]))

    if not added:
        print('没有新增')
        return
    live.extend([{k: v for k, v in s.items() if k != '_verify'} for s in added])
    json.dump(live, io.open(live_path, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=2)
    print('并入 %d 条（跳过 %d），sources_live.json 现在 %d 条'
          % (len(added), skipped, len(live)))


if __name__ == '__main__':
    main(sys.argv)