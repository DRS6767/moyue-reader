"""把公开 Legado 书源集合筛成 App 内置的 assets/sources_pack.json。

用法（在项目根目录）：
    python tool/build_source_pack.py <精选.json> <全量.json> <探活结果.json> [书名探活结果.json]

三步：
1. 去重（同一 bookSourceUrl 只留一条，带 #备注 后缀的先剥掉）；
2. 过滤：搜索 / 目录 / 正文四个环节里含 @js: / <js> / @XPath: / @json: / $. 的丢掉
   —— 我们的 legado_rule.dart 不支持这些，导进来只会「搜不到」；
3. 探活：按 searchUrl 真打一次搜索，把结果（状态码 / 字节数 / 是否命中关键词 /
   耗时）读回来，决定默认开关。

默认开关的规则：
  · 探活命中关键词、且是同域名里最快的那一条 → enabled=true；
  · 其余一律 enabled=false（留在库里让用户手动开，不污染搜索预算）。
"""
import json, re, sys, collections

KEEP = [
    'bookSourceName', 'bookSourceUrl', 'bookSourceGroup', 'bookSourceType',
    'bookSourceComment', 'searchUrl', 'header', 'ruleSearch', 'ruleBookInfo',
    'ruleToc', 'ruleContent', 'exploreUrl', 'ruleExplore',
]


def base_url(u):
    u = (u or '').strip().split('#')[0].strip()
    return re.sub(r'/+$', '', u)


def host_of(u):
    m = re.match(r'^https?://([^/]+)', u or '')
    return (m.group(1).lower() if m else u)


def has_unsupported(v):
    if not isinstance(v, str):
        return False
    if '@js:' in v or '<js>' in v or '@JS:' in v or '<JS>' in v:
        return True
    if '@XPath:' in v or '@xpath:' in v or '@json:' in v:
        return True
    if v.strip().startswith('$') or '$.' in v:
        return True
    return False


def runnable(s):
    rs = s.get('ruleSearch') or {}
    rt = s.get('ruleToc') or {}
    rc = s.get('ruleContent') or {}
    if not s.get('searchUrl') or has_unsupported(s['searchUrl']):
        return False
    for k in ('bookList', 'name', 'bookUrl'):
        if has_unsupported(rs.get(k, '')):
            return False
    for k in ('chapterList', 'chapterName', 'chapterUrl'):
        if has_unsupported(rt.get(k, '')):
            return False
    if has_unsupported(rc.get('content', '')) or not rc.get('content'):
        return False
    return bool(rt.get('chapterList'))


def main():
    pick_path, full_path, probe_path = sys.argv[1], sys.argv[2], sys.argv[3]
    title_probe_path = sys.argv[4] if len(sys.argv) > 4 else ''
    pick = json.load(open(pick_path, encoding='utf-8'))
    full = json.load(open(full_path, encoding='utf-8'))
    probe = json.load(open(probe_path, encoding='utf-8'))
    title_probe = (
        json.load(open(title_probe_path, encoding='utf-8'))
        if title_probe_path
        else []
    )

    merged = {}
    for s in pick + full:
        u = base_url(s.get('bookSourceUrl'))
        if not u:
            continue
        s['bookSourceUrl'] = u
        key = u.lower()
        prev = merged.get(key)
        if prev is None:
            merged[key] = s
        else:
            # 规则更全的那条优先（bookInfo 字段多者）
            w = lambda x: len([1 for v in (x.get('ruleBookInfo') or {}).values() if v])
            if w(s) > w(prev):
                merged[key] = s

    pool = [s for s in merged.values() if runnable(s)]

    # 探活结果按 url 对齐：status / bytes / hit / ms
    stat = {base_url(r[1]).lower(): r for r in probe}

    # 按书名探活命中的源：把它们排到最前。前台只跑权重最高的 60 个源，
    # 用户点名的书要是排在第 200 位，第一段就永远搜不到它。
    title_hit = {
        base_url(r[1]).lower()
        for r in title_probe
        if len(r) > 4 and r[4] == 'HIT'
    }

    def rank(s):
        r = stat.get(s['bookSourceUrl'].lower())
        if not r:
            return (9, 10 ** 9)
        status, nbytes, hit, ms = r[2], r[3], r[4], r[5]
        if s['bookSourceUrl'].lower() in title_hit:
            return (-1, ms if ms else 10 ** 6)
        if status == '200' and nbytes > 1500 and hit == 'HIT':
            return (0, ms)
        if status == '200' and nbytes > 1500:
            return (1, ms)
        return (2, ms if ms else 10 ** 9)

    pool.sort(key=rank)

    # 同域名只默认打开最快的一条：同一站的多条源规则往往只差一个频道，
    # 同时打开等于把同一份站点的限流翻几倍打。
    enabled_hosts = set()
    for s in pool:
        r = stat.get(s['bookSourceUrl'].lower())
        u = s['bookSourceUrl'].lower()
        # 两种可默认打开的源：搜索接口探活通过（通用关键词有命中），
        # 或者用户点名的那本书真的在它的搜索结果里。
        # 同域名只开第一条 —— 一个站开多条等于把同一份限流翻几倍打。
        alive = u in title_hit or (
            bool(r) and r[2] == '200' and r[3] > 1500 and r[4] == 'HIT'
        )
        h = host_of(s['bookSourceUrl'])
        s['enabled'] = bool(alive and h not in enabled_hosts)
        if s['enabled']:
            enabled_hosts.add(h)
        # 大包里的源统一挂一个分组标记，方便用户在书源页一眼看出「哪些是批量包」
        g = (s.get('bookSourceGroup') or '').strip()
        s['bookSourceGroup'] = f'{g} · 书源包' if g else '书源包'

    out = []
    for s in pool:
        d = {k: s[k] for k in KEEP if k in s and s[k] not in (None, '')}
        d['bookSourceUrl'] = s['bookSourceUrl']
        d['enabled'] = bool(s.get('enabled'))
        out.append(d)

    dst = 'assets/sources_pack.json'
    with open(dst, 'w', encoding='utf-8', newline='') as f:
        json.dump(out, f, ensure_ascii=False, separators=(',', ':'))

    on = sum(1 for s in out if s['enabled'])
    print(f'写 {dst}：{len(out)} 条源，其中默认启用 {on} 条（{len(enabled_hosts)} 个域名）')
    print(f'其中「有目标书」的源：{len(title_hit)} 条（已排在队首并默认打开）')
    print('域名前 12：', collections.Counter(host_of(s['bookSourceUrl']) for s in out).most_common(12))


if __name__ == '__main__':
    main()
