# -*- coding: utf-8 -*-
"""把 tool/fixed_selector_sources.json 的 24 条修复源按 host 合并进 assets/sources_live.json。

规则：
- 规范化 host：去协议 / 去 www. / 小写
- 池里同 host -> 覆盖 ruleToc / ruleContent（修复版未定义的 cleanTag / cleanTxt 保持原样）
  分组改为 '实网验收通过·选择器修复'
- 池里没有 -> 整条追加
- 文件格式保持：UTF-8 无 BOM、indent=1、CRLF、无尾换行（与现有文件字节一致）
"""
import io
import json
import sys
from urllib.parse import urlparse

LIVE = 'assets/sources_live.json'
FIXED = 'tool/fixed_selector_sources.json'
OUT = 'tool/merge_pool24_report.json'


def norm(u):
    u = u.strip()
    if '://' not in u:
        u = 'http://' + u
    h = urlparse(u).netloc.lower()
    return h[4:] if h.startswith('www.') else h


def load(p):
    with io.open(p, encoding='utf-8') as f:
        return json.load(f)


def dump_like(path, data):
    txt = json.dumps(data, ensure_ascii=False, indent=1).replace('\n', '\r\n')
    with io.open(path, 'w', encoding='utf-8', newline='') as f:
        f.write(txt)


def main():
    live = load(LIVE)
    fixed = load(FIXED)
    before_n = len(live)
    before_hosts = {norm(s['bookSourceUrl']) for s in live}

    index = {}
    for i, s in enumerate(live):
        index.setdefault(norm(s['bookSourceUrl']), []).append(i)

    added, overridden, name_fixed = [], [], []
    # 池里 www./非 www. 键会重复指向同一 host，按 normalized host 去重（规则一致）
    done = set()
    for key, rec in fixed.items():
        h = norm(rec['bookSourceUrl'])
        if h in done:
            continue
        done.add(h)
        if h in index:
            for i in index[h]:
                s = live[i]
                s['ruleToc'] = rec['ruleToc']
                s['ruleContent'] = rec['ruleContent']
                if 'cleanTag' in rec:
                    s['cleanTag'] = rec['cleanTag']
                if 'cleanTxt' in rec:
                    s['cleanTxt'] = rec['cleanTxt']
                s['bookSourceGroup'] = '实网验收通过·选择器修复'
                s['enabled'] = True
                overridden.append({'host': h, 'index': i, 'name': s['bookSourceName'],
                                   'url': s['bookSourceUrl']})
            # 名称修复：只处理「名字里的 host 被截断（丢首字母）」或「域名后缀与 URL 不符」，其余保留原名
            for i in index[h]:
                s = live[i]
                label = s['bookSourceName'].split(' · ')[0]
                truncated = label and label == h[1:] and len(h) - len(label) == 1
                suffix_bad = ('.' in label and label.split('.')[-1] != h.split('.')[-1])
                if truncated or suffix_bad:
                    old = s['bookSourceName']
                    s['bookSourceName'] = '%s · 自动配源' % h
                    name_fixed.append({'index': i, 'old': old, 'new': s['bookSourceName']})
            continue

        new = json.loads(json.dumps(rec, ensure_ascii=False))
        new['enabled'] = True
        new['bookSourceGroup'] = '实网验收通过·选择器修复'
        if not (new['bookSourceName'].split(' ')[0] == h):
            new['bookSourceName'] = '%s · 自动配源' % h
        live.append(new)
        added.append({'host': h, 'url': new['bookSourceUrl'], 'name': new['bookSourceName']})

    dump_like(LIVE, live)

    # ---- 自检 ----
    chk = load(LIVE)
    hosts = [norm(s['bookSourceUrl']) for s in chk]
    dup = sorted({h for h in hosts if hosts.count(h) > 1})
    bad_toc = [s['bookSourceName'] for s in chk if not (s.get('ruleToc') or {}).get('chapterList')]
    bad_content = [s['bookSourceName'] for s in chk if not (s.get('ruleContent') or {}).get('content')]
    disabled = [s['bookSourceName'] for s in chk if not s.get('enabled')]
    report = {
        'before': before_n,
        'after': len(chk),
        'unique_hosts_before': len(before_hosts),
        'unique_hosts_after': len(set(hosts)),
        'dup_hosts_after': dup,
        'disabled': disabled,
        'empty_chapterList': bad_toc,
        'empty_content': bad_content,
        'added': added,
        'overridden': overridden,
        'name_fixed': name_fixed,
        'groups': {g: sum(1 for s in chk if s.get('bookSourceGroup') == g)
                   for g in sorted({s.get('bookSourceGroup') for s in chk})},
    }
    with io.open(OUT, 'w', encoding='utf-8', newline='') as f:
        json.dump(report, f, ensure_ascii=False, indent=2)
    print(json.dumps({k: v for k, v in report.items() if k not in ('overridden', 'added')},
                     ensure_ascii=False, indent=2))
    print('added hosts:', [a['host'] for a in added])
    print('overridden hosts:', sorted({o['host'] for o in overridden}))


if __name__ == '__main__':
    sys.exit(main())
