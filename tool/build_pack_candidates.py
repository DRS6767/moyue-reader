# -*- coding: utf-8 -*-
"""把 sources_pack.json 摊成验收脚本吃的 Map（key = host）。

为什么要摊成 Map 而不是 List：`test/source_verify.manual.dart` 从 v1.26.9x
起就按 `Map<host, source>` 读输入，键用来回填 `_samples` / `_tocUrls`。
塞 List 进去第一步 `jsonDecode(...) as Map` 就抛了。

顺手做两件筛：
  1. 已经进了 `sources_live.json` 的域名不再重复验（那是 49 条已通过的）；
  2. 规则里带 `@js:` / `<js>` / `@XPath:` / `$.` 的跳过 —— 我们的规则引擎
     跑不了这些写法，塞进去只会空转，白占一个工作位。
"""
import json
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

UNSUPPORTED = ('@js:', '<js>', '@JS:', '@XPath:', '@xpath:', '@json:', '$.', '$..')


def load(p):
    with open(p, encoding='utf-8') as f:
        d = json.load(f)
    return d if isinstance(d, list) else d.get('sources', [])


def host_of(url):
    u = (url or '').strip()
    for pre in ('https://', 'http://'):
        if u.startswith(pre):
            u = u[len(pre):]
            break
    return u.split('/')[0].split(':')[0].lower()


def unsupported(v):
    if not v:
        return False
    return any(x in v for x in UNSUPPORTED)


def main():
    pack = load(os.path.join(ROOT, 'assets', 'sources_pack.json'))
    live = load(os.path.join(ROOT, 'assets', 'sources_live.json'))

    done = {host_of(s.get('bookSourceUrl')) for s in live}
    out = {}
    skip_done = skip_rule = skip_bad = 0

    for s in pack:
        h = host_of(s.get('bookSourceUrl'))
        if not h:
            skip_bad += 1
            continue
        if h in done:
            skip_done += 1
            continue
        if not (s.get('searchUrl') or '').strip():
            skip_bad += 1
            continue
        # 规则里出现脚本 / XPath / JSONPath 的，本引擎跑不了
        blob = json.dumps(
            {k: s.get(k) for k in ('searchUrl', 'ruleSearch', 'ruleToc', 'ruleBookInfo', 'ruleContent')},
            ensure_ascii=False)
        if unsupported(blob):
            skip_rule += 1
            continue
        # 同域名只留第一条（不同子域算不同站）
        out.setdefault(h, s)

    dst = os.path.join(ROOT, 'tool', 'pack_candidates.json')
    with open(dst, 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False)
    print('待验 %d 条' % len(out))
    print('  跳过：已在 live %d / 规则跑不了 %d / 无 searchUrl %d' %
          (skip_done, skip_rule, skip_bad))
    print('  写入', dst)


main()